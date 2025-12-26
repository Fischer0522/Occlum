//! Block device wrapper, currently used for the DevFS.
use super::{BlockDevice, BlockDeviceExt, RawDisk, GB};
use crate::blk::crypt_disk::CryptDisk;
use crate::ctor::dtor;
pub use crate::error::Result;
use crate::fs::*;
use crate::prelude::*;
use crate::util::sgx::get_autokey;
use core::any::Any;
use rcore_fs::vfs::{self, FileType, INode, Metadata, Timespec};
use std::path::PathBuf;
use sworndisk_v2::{
    print_all_cost_stats, print_cost_stats_json, AeadKey, SwornDisk, BLOCK_SIZE, CONFIG, WAF_STATS,
};

lazy_static! {
    pub static ref SWORNDISK: RwLock<Option<Arc<SwornDisk<RawDisk>>>> = { RwLock::new(None) };
    pub static ref SWORNDISK_METADATA: RwLock<SwornDiskMeta> =
        { RwLock::new(SwornDiskMeta::default()) };
    pub static ref CRYPTDISK: RwLock<Option<Arc<CryptDisk<RawDisk>>>> = { RwLock::new(None) };
    pub static ref CRYPTDISK_METADATA: RwLock<CryptDiskMeta> =
        { RwLock::new(CryptDiskMeta::default()) };
}

/// Print WAF statistics at program exit
#[dtor]
fn print_waf_stats_on_exit() {
    if CONFIG.get().stat_waf {
        WAF_STATS.print();
    }
}

/// Print Cost statistics at program exit
#[dtor]
fn print_cost_stats_on_exit() {
    if CONFIG.get().stat_cost {
        println!("\n========== COST_STATS_JSON ==========");
        print_cost_stats_json();
        println!("=====================================");
    }
}

pub const DEV_SWORNDISK: &str = "sworndisk";
pub const DEV_CRYPTDISK: &str = "cryptdisk";

/// Block device wrapper.
pub struct DevDisk {
    disk: Arc<dyn BlockDevice>,
}

impl DevDisk {
    pub fn open_or_create(name: &str) -> Result<Self> {
        let disk: Arc<dyn BlockDevice> = match name {
            // Currently only support SwornDisk
            DEV_SWORNDISK => {
                let mut sworndisk_opt = SWORNDISK.write().unwrap();
                if let Some(sworndisk) = sworndisk_opt.as_ref() {
                    sworndisk.clone()
                } else {
                    let metadata = SWORNDISK_METADATA.read().unwrap();
                    if !metadata.is_setup {
                        return_errno!(EINVAL, "SwornDisk not set up");
                    }
                    let total_blocks = metadata.size / BLOCK_SIZE;
                    let image_path = {
                        let mut path = metadata.image_dir.clone();
                        path.push("sworndisk.image");
                        path
                    };
                    println!(
                        "SwornDisk config: cache_size={}, two_level_caching={}, delayed_reclamation={}, stat_waf={}, stat_cost={}, enable_gc={}, sync_atomicity={}",
                        metadata.cache_size,
                        metadata.two_level_caching,
                        metadata.delayed_reclamation,
                        metadata.stat_waf,
                        metadata.stat_cost,
                        metadata.enable_gc,
                        metadata.sync_atomicity,
                    );
                    let config = sworndisk_v2::Config {
                        cache_size: metadata.cache_size,
                        two_level_caching: metadata.two_level_caching,
                        delayed_reclamation: metadata.delayed_reclamation,
                        stat_waf: metadata.stat_waf,
                        stat_cost: metadata.stat_cost,
                        enable_gc: metadata.enable_gc,
                        victim_policy: None,
                        sync_atomicity: metadata.sync_atomicity,
                    };
                    let raw_disk =
                        RawDisk::open_or_create(total_blocks, image_path.to_str().unwrap())?;
                    let root_key = metadata.root_key;

                    let sworndisk = Arc::new(
                        SwornDisk::open(raw_disk.clone(), root_key, None, Some(config.clone()))
                            .unwrap_or_else(|_e| {
                                println!("Creating new SwornDisk");
                                SwornDisk::create(raw_disk, root_key, None, Some(config)).unwrap()
                            }),
                    );
                    sworndisk_opt.insert(sworndisk.clone());
                    sworndisk
                }
            }
            DEV_CRYPTDISK => {
                let mut cryptdisk_opt = CRYPTDISK.write().unwrap();
                if let Some(cryptdisk) = cryptdisk_opt.as_ref() {
                    cryptdisk.clone()
                } else {
                    let metadata = CRYPTDISK_METADATA.read().unwrap();
                    if !metadata.is_setup {
                        return_errno!(EINVAL, "CryptDisk not set up");
                    }
                    let total_blocks = metadata.size / BLOCK_SIZE;
                    let image_path = {
                        let mut path = metadata.image_dir.clone();
                        path.push("cryptdisk.image");
                        path
                    };
                    let raw_disk =
                        RawDisk::open_or_create(total_blocks, image_path.to_str().unwrap())?;
                    let cryptdisk = Arc::new(CryptDisk::create(raw_disk, metadata.cache_size));
                    cryptdisk_opt.insert(cryptdisk.clone());
                    cryptdisk
                }
            }
            _ => return_errno!(EINVAL, "Unrecognized block device"),
        };
        Ok(Self { disk })
    }

    pub fn disk(&self) -> Arc<dyn BlockDevice> {
        self.disk.clone()
    }
}

// Used for registering the disk to the DevFS
impl INode for DevDisk {
    fn read_at(&self, offset: usize, buf: &mut [u8]) -> vfs::Result<usize> {
        if rw_args_block_aligned(offset, buf.len()) {
            self.disk
                .read_blocks((offset / BLOCK_SIZE) as _, &mut [buf])?;
        } else {
            self.disk.read_bytes(offset, buf)?;
        }

        Ok(buf.len())
    }

    fn write_at(&self, offset: usize, buf: &[u8]) -> vfs::Result<usize> {
        if rw_args_block_aligned(offset, buf.len()) {
            self.disk.write_blocks((offset / BLOCK_SIZE) as _, &[buf])?;
        } else {
            self.disk.write_bytes(offset, buf)?;
        }

        Ok(buf.len())
    }

    fn metadata(&self) -> vfs::Result<Metadata> {
        Ok(Metadata {
            dev: 0,
            inode: 0xfe23_1d08,
            size: self.disk.total_bytes(),
            blk_size: BLOCK_SIZE,
            blocks: self.disk.total_blocks(),
            atime: Timespec { sec: 0, nsec: 0 },
            mtime: Timespec { sec: 0, nsec: 0 },
            ctime: Timespec { sec: 0, nsec: 0 },
            type_: FileType::File,
            mode: 0o666,
            nlinks: 1,
            uid: 0,
            gid: 0,
            rdev: 0,
        })
    }

    fn sync_all(&self) -> vfs::Result<()> {
        self.disk.sync()?;
        Ok(())
    }

    fn sync_data(&self) -> vfs::Result<()> {
        self.disk.sync()?;
        Ok(())
    }

    fn resize(&self, len: usize) -> vfs::Result<()> {
        // Block device has fixed size, check if requested size is within capacity
        if len > self.disk.total_bytes() {
            return Err(vfs::FsError::NoDeviceSpace);
        }
        Ok(())
    }

    fn as_any_ref(&self) -> &dyn Any {
        self
    }
}

fn rw_args_block_aligned(offset: usize, buf_len: usize) -> bool {
    if offset % BLOCK_SIZE == 0 && buf_len > 0 && buf_len % BLOCK_SIZE == 0 {
        true
    } else {
        false
    }
}

/// Metadata for SwornDisk.
#[derive(Debug)]
pub struct SwornDiskMeta {
    size: usize,
    cache_size: usize,
    stat_waf: bool,
    stat_cost: bool,
    two_level_caching: bool,
    delayed_reclamation: bool,
    enable_gc: bool,
    sync_atomicity: bool,
    root_key: AeadKey,
    image_dir: PathBuf,
    is_setup: bool,
}

impl Default for SwornDiskMeta {
    fn default() -> Self {
        Self {
            size: 0,
            cache_size: usize::MAX,
            stat_waf: false,
            stat_cost: false,
            two_level_caching: false,
            delayed_reclamation: false,
            enable_gc: false,
            sync_atomicity: true,
            root_key: AeadKey::default(),
            image_dir: PathBuf::from("run"),
            is_setup: false,
        }
    }
}

impl SwornDiskMeta {
    pub fn setup(
        disk_size: u64,
        user_key: &Option<sgx_key_128bit_t>,
        source_path: Option<&PathBuf>,
        cache_size: Option<u64>,
        stat_waf: Option<bool>,
        stat_cost: Option<bool>,
        two_level_caching: Option<bool>,
        delayed_reclamation: Option<bool>,
        enable_gc: Option<bool>,
        sync_atomicity: Option<bool>,
    ) -> Result<()> {
        println!("SwornDisk::setup");
        let mut metadata = SWORNDISK_METADATA.write().unwrap();
        if metadata.is_setup {
            return_errno!(EEXIST, "SwornDisk already set up");
        };
        if disk_size < (5 * GB) as _ {
            return_errno!(EINVAL, "Disk size too small for SwornDisk");
        };

        let default_config = sworndisk_v2::Config::default();
        metadata.size = disk_size as _;
        metadata.cache_size = cache_size.unwrap_or(u64::MAX) as _;
        metadata.stat_waf = stat_waf.unwrap_or(default_config.stat_waf);
        metadata.stat_cost = stat_cost.unwrap_or(default_config.stat_cost);
        metadata.two_level_caching = two_level_caching.unwrap_or(default_config.two_level_caching);
        metadata.delayed_reclamation =
            delayed_reclamation.unwrap_or(default_config.delayed_reclamation);
        metadata.enable_gc = enable_gc.unwrap_or(default_config.enable_gc);
        metadata.sync_atomicity = sync_atomicity.unwrap_or(default_config.sync_atomicity);
        if let Some(source_path) = source_path {
            metadata.image_dir = source_path.clone();
        }
        let root_key = if let Some(user_key) = user_key {
            *user_key
        } else {
            get_autokey(&metadata.image_dir)?
        };
        metadata.root_key = AeadKey::from(root_key);
        metadata.is_setup = true;
        Ok(())
    }

    pub fn is_setup() -> bool {
        SWORNDISK_METADATA.read().unwrap().is_setup
    }
}

#[derive(Debug)]
pub struct CryptDiskMeta {
    size: usize,
    cache_size: usize,
    image_dir: PathBuf,
    is_setup: bool,
}

impl Default for CryptDiskMeta {
    fn default() -> Self {
        Self {
            size: 0,
            cache_size: 0,
            image_dir: PathBuf::from("run"),
            is_setup: false,
        }
    }
}

impl CryptDiskMeta {
    pub fn setup(
        disk_size: u64,
        source_path: Option<&PathBuf>,
        cache_size: Option<u64>,
    ) -> Result<()> {
        println!("CryptDisk::setup");
        let mut metadata = CRYPTDISK_METADATA.write().unwrap();
        if metadata.is_setup {
            return_errno!(EEXIST, "CryptDisk already set up");
        };
        if disk_size < (5 * GB) as _ {
            return_errno!(EINVAL, "Disk size too small for CryptDisk");
        };
        metadata.size = disk_size as _;
        metadata.cache_size = cache_size.unwrap_or(0) as _;
        if let Some(source_path) = source_path {
            metadata.image_dir = source_path.clone();
        }
        metadata.is_setup = true;
        Ok(())
    }

    pub fn is_setup() -> bool {
        CRYPTDISK_METADATA.read().unwrap().is_setup
    }
}
