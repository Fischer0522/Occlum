use core::num::NonZeroUsize;
use ext2_rs::{Bid, BlockDevice, FsError as Ext2Error};
use lru::LruCache;
use sgx_tcrypto::{rsgx_rijndael128GCM_decrypt, rsgx_rijndael128GCM_encrypt};
use sgx_types::sgx_status_t;
use spin::Mutex;
use std::fmt;
use std::vec::Vec;
use sworndisk_v2::{AeadKey, SwornDisk, BLOCK_SIZE};
use sworndisk_v2::{
    BlockId, BlockSet, Buf, BufMut, BufRef, Errno as SwornErrno, Error as SwornError,
};

pub struct CryptDisk<D: BlockSet> {
    disk: D,
    cache: Option<Mutex<LruCache<Bid, Buf>>>,
}

struct BufMutVec<'a> {
    bufs: &'a mut [BufMut<'a>],
    nblocks: usize,
}

impl<'a> BufMutVec<'a> {
    pub fn from_bufs(bufs: &'a mut [BufMut<'a>]) -> Self {
        debug_assert!(bufs.len() > 0);
        let nblocks = bufs
            .iter()
            .map(|buf| buf.nblocks())
            .fold(0_usize, |sum, nblocks| sum.saturating_add(nblocks));
        Self { bufs, nblocks }
    }

    pub fn nblocks(&self) -> usize {
        self.nblocks
    }

    pub fn nth_buf_mut_slice(&mut self, mut nth: usize) -> &mut [u8] {
        debug_assert!(nth < self.nblocks);
        for buf in self.bufs.iter_mut() {
            let nblocks = buf.nblocks();
            if nth >= buf.nblocks() {
                nth -= nblocks;
            } else {
                return &mut buf.as_mut_slice()[nth * BLOCK_SIZE..(nth + 1) * BLOCK_SIZE];
            }
        }
        &mut []
    }
}

impl<D: BlockSet> CryptDisk<D> {
    pub fn create(disk: D, cache_size: usize) -> Self {
        if cache_size > 0 && cache_size != usize::MAX {
            println!("CryptDisk::create with cache_size={}", cache_size);
            let cache_size = cache_size / BLOCK_SIZE;
            Self {
                disk,
                cache: Some(Mutex::new(LruCache::new(
                    NonZeroUsize::new(cache_size).unwrap(),
                ))),
            }
        } else {
            println!("CryptDisk::create with cache_size=0");
            Self { disk, cache: None }
        }
    }

    pub fn read_block(&self, bid: Bid, mut block: BufMut) -> Result<(), Ext2Error> {
        // Check cache first (cache stores plaintext)
        if let Some(cache) = &self.cache {
            if let Some(buf) = cache.lock().get(&bid) {
                block.as_mut_slice().copy_from_slice(buf.as_slice());
                return Ok(());
            }
        }
        // Cache miss: read from disk and decrypt
        dummy_decrypt();
        self.disk.read(bid as _, block)?;
        Ok(())
    }

    pub fn write_block(&self, bid: Bid, block: BufRef) -> Result<(), Ext2Error> {
        // Cache each block individually
        if let Some(cache) = &self.cache {
            let nblocks = block.nblocks();
            let mut cache_guard = cache.lock();
            for i in 0..nblocks {
                let mut buf = Buf::alloc(1)?;
                let start = i * BLOCK_SIZE;
                let end = start + BLOCK_SIZE;
                buf.as_mut_slice()
                    .copy_from_slice(&block.as_slice()[start..end]);
                cache_guard.put(bid + i as Bid, buf);
            }
        }
        dummy_encrypt();
        self.disk.write(bid as _, block)?;
        Ok(())
    }

    pub fn read_multi_blocks<'a>(
        &self,
        bid: Bid,
        blocks: &'a mut [BufMut<'a>],
    ) -> Result<(), Ext2Error> {
        let mut buf_vec = BufMutVec::from_bufs(blocks);
        let n_blocks = buf_vec.nblocks();

        // Track which blocks are cached
        let mut cached = vec![false; n_blocks];
        let mut all_cached = true;

        if let Some(cache) = &self.cache {
            let mut cache_guard = cache.lock();
            for i in 0..n_blocks {
                if let Some(buf) = cache_guard.get(&(bid + i as Bid)) {
                    buf_vec.nth_buf_mut_slice(i).copy_from_slice(buf.as_slice());
                    cached[i] = true;
                } else {
                    all_cached = false;
                }
            }
        } else {
            all_cached = false;
        }

        // If all blocks are cached, return early
        if all_cached {
            return Ok(());
        }

        // Read from disk and fill uncached blocks
        let mut cipher_buf = Buf::alloc(n_blocks)?;
        self.disk.read(bid as _, cipher_buf.as_mut())?;

        for i in 0..n_blocks {
            if cached[i] {
                continue; // Skip already cached blocks
            }
            let plain_buf = buf_vec.nth_buf_mut_slice(i);
            dummy_decrypt();
            plain_buf.copy_from_slice(&cipher_buf.as_slice()[i * BLOCK_SIZE..(i + 1) * BLOCK_SIZE]);
        }
        Ok(())
    }

    pub fn write_multi_blocks(&self, bid: Bid, blocks: &[&[u8]]) -> Result<(), Ext2Error> {
        let n_blocks = blocks.len();

        let mut buf = Buf::alloc(n_blocks)?;
        for (i, block) in blocks.iter().enumerate() {
            dummy_encrypt();
            let plain_buf = &mut buf.as_mut_slice()[i * BLOCK_SIZE..(i + 1) * BLOCK_SIZE];
            if let Some(cache) = &self.cache {
                let mut buf = Buf::alloc(1)?;
                buf.as_mut_slice().copy_from_slice(block);
                cache.lock().put(bid + i as Bid, buf);
            }
            plain_buf.copy_from_slice(block);
        }
        self.disk.write(bid as _, buf.as_ref())?;
        Ok(())
    }
}

impl<D: BlockSet> BlockDevice for CryptDisk<D> {
    fn total_blocks(&self) -> usize {
        self.disk.nblocks()
    }

    fn read_blocks(&self, bid: Bid, blocks: &mut [&mut [u8]]) -> Result<(), Ext2Error> {
        if blocks.len() == 1 {
            self.read_block(
                bid,
                BufMut::try_from(blocks.first_mut().unwrap().as_mut()).unwrap(),
            )?;
            return Ok(());
        }
        let mut bufs = blocks
            .iter_mut()
            .map(|block| BufMut::try_from(block.as_mut()).unwrap())
            .collect::<Vec<_>>();
        self.read_multi_blocks(bid as _, &mut bufs)?;
        Ok(())
    }

    fn write_blocks(&self, bid: Bid, blocks: &[&[u8]]) -> Result<(), Ext2Error> {
        if blocks.len() == 1 {
            self.write_block(
                bid,
                BufRef::try_from(blocks.first().unwrap().as_ref()).unwrap(),
            )?;
            return Ok(());
        }
        self.write_multi_blocks(bid, blocks)?;
        Ok(())
    }

    fn sync(&self) -> Result<(), Ext2Error> {
        self.disk.flush().unwrap();
        Ok(())
    }
}

fn dummy_encrypt() {
    let plaintext = [0; BLOCK_SIZE];
    let mut ciphertext = [0; BLOCK_SIZE];
    let mut remain = ciphertext.len();
    debug_assert!(ciphertext.len() == plaintext.len());
    debug_assert!(remain % BLOCK_SIZE == 0);
    // Encrypt data in units of blocks to simulate the behaviors when
    // different blocks are required to have different keys.
    while remain > 0 {
        let pb = &plaintext[..BLOCK_SIZE];
        let cb = &mut ciphertext[..BLOCK_SIZE];

        let mut gmac = [0; 16];
        let aes_key: [u8; 16] = [1; 16];
        let nonce: [u8; 12] = [2; 12];
        let aad: [u8; 0] = [0; 0];
        rsgx_rijndael128GCM_encrypt(&aes_key, pb, &nonce, &aad, cb, &mut gmac).unwrap();

        remain -= BLOCK_SIZE;
    }
}

fn dummy_decrypt() {
    let mut plaintext = [0; BLOCK_SIZE];
    let mut ciphertext = [0; BLOCK_SIZE];
    let mut remain = ciphertext.len();
    debug_assert!(ciphertext.len() == plaintext.len());
    debug_assert!(remain % BLOCK_SIZE == 0);
    // Decrypt data in units of blocks to simulate the behaviors when
    // different blocks are required to have different keys.
    while remain > 0 {
        let cb = &ciphertext[..BLOCK_SIZE];
        let pb = &mut plaintext[..BLOCK_SIZE];

        let gmac = [0; 16];
        let aes_key: [u8; 16] = [1; 16];
        let nonce: [u8; 12] = [2; 12];
        let aad: [u8; 0] = [0; 0];
        let sgx_res = rsgx_rijndael128GCM_decrypt(&aes_key, cb, &nonce, &aad, &gmac, pb);
        match sgx_res {
            Ok(()) => (),
            // MAC mismatch is expected as our naive implementation does not persist
            // the correct MACs.
            Err(sgx_status_t::SGX_ERROR_MAC_MISMATCH) => (),
            _ => panic!("this should not happen"),
        }

        remain -= BLOCK_SIZE;
    }
}
