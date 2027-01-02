//! In-place Mach-O 64-bit ad-hoc `LC_CODE_SIGNATURE` page-hash updater.
//!
//! When `native_bootstrap_embedder` patches the 4 KiB configuration buffer
//! inside a Mach-O executable, file offsets, segment layouts, and `codeLimit`
//! do not change. On macOS Apple Silicon (`arm64`), `amfi` kills executables
//! whose mapped bytes no longer match the SHA-256 page digests recorded in
//! `LC_CODE_SIGNATURE`. Updating the ad-hoc `CS_CodeDirectory` page hashes
//! directly in pure Rust allows any exec platform (Linux, Windows, or macOS)
//! to cross-embed valid ad-hoc signed macOS launchers.

use anyhow::{Context, Result, bail};
use sha2::{Digest, Sha256};

const MH_MAGIC_64_LE: u32 = 0xFEED_FACF;
const FAT_MAGIC: u32 = 0xCAFE_BABE;
const FAT_CIGAM: u32 = 0xBEBA_FECA;
const FAT_MAGIC_64: u32 = 0xCAFE_BABF;
const FAT_CIGAM_64: u32 = 0xBFBA_FECA;

const MACH_HEADER_64_SIZE: usize = 32;
const CPU_TYPE_ARM64: u32 = 0x0100_000C;
const LC_CODE_SIGNATURE: u32 = 0x1D;

const CSMAGIC_EMBEDDED_SIGNATURE: u32 = 0xFADE_0CC0;
const CSMAGIC_CODEDIRECTORY: u32 = 0xFADE_0C02;
const CSSLOT_CODEDIRECTORY: u32 = 0;
const CSSLOT_ALTERNATE_CODEDIRECTORIES: u32 = 0x1000;
const CSSLOT_ALTERNATE_CODEDIRECTORY_LIMIT: u32 = 0x1005;

const CS_ADHOC: u32 = 0x0000_0002;
const CS_HASHTYPE_SHA256: u8 = 2;
const CS_HASHTYPE_SHA256_TRUNCATED: u8 = 3;
const CS_CD_BASE_HEADER_SIZE: usize = 44;
const CS_CD_VERSION_CODE_LIMIT_64: u32 = 0x20300;
const CS_CD_CODE_LIMIT_64_END: usize = 64;

fn read_le_u32(buf: &[u8], offset: usize) -> Result<u32> {
    let end = offset
        .checked_add(4)
        .context("Mach-O u32 offset overflow")?;
    let bytes: [u8; 4] = buf
        .get(offset..end)
        .with_context(|| format!("Mach-O truncated while reading u32 at offset {offset}"))?
        .try_into()
        .context("invalid u32 slice length")?;
    Ok(u32::from_le_bytes(bytes))
}

fn read_be_u32(buf: &[u8], offset: usize) -> Result<u32> {
    let end = offset
        .checked_add(4)
        .context("code signature u32 offset overflow")?;
    let bytes: [u8; 4] = buf
        .get(offset..end)
        .with_context(|| {
            format!("Mach-O code signature truncated while reading u32 at offset {offset}")
        })?
        .try_into()
        .context("invalid u32 slice length")?;
    Ok(u32::from_be_bytes(bytes))
}

fn read_be_u64(buf: &[u8], offset: usize) -> Result<u64> {
    let end = offset
        .checked_add(8)
        .context("code signature u64 offset overflow")?;
    let bytes: [u8; 8] = buf
        .get(offset..end)
        .with_context(|| {
            format!("Mach-O code signature truncated while reading u64 at offset {offset}")
        })?
        .try_into()
        .context("invalid u64 slice length")?;
    Ok(u64::from_be_bytes(bytes))
}

fn find_code_signature_command(buf: &[u8]) -> Result<(u32, Option<(usize, usize)>)> {
    if buf.len() < MACH_HEADER_64_SIZE {
        bail!("Mach-O binary is truncated before end of mach_header_64");
    }
    let cputype = read_le_u32(buf, 4)?;
    let ncmds = read_le_u32(buf, 16)? as usize;
    let sizeofcmds = read_le_u32(buf, 20)? as usize;
    let cmds_end = MACH_HEADER_64_SIZE
        .checked_add(sizeofcmds)
        .context("Mach-O sizeofcmds overflow")?;
    if cmds_end > buf.len() {
        bail!("Mach-O load commands extend past end of file");
    }

    let mut offset = MACH_HEADER_64_SIZE;
    for _ in 0..ncmds {
        if offset.checked_add(8).is_none_or(|end| end > cmds_end) {
            bail!("Mach-O load command truncated at offset {offset}");
        }
        let cmd = read_le_u32(buf, offset)?;
        let cmdsize = read_le_u32(buf, offset + 4)? as usize;
        if cmdsize < 8 || offset.checked_add(cmdsize).is_none_or(|end| end > cmds_end) {
            bail!("invalid Mach-O load command size {cmdsize} at offset {offset}");
        }
        if cmd == LC_CODE_SIGNATURE {
            if cmdsize < 16 {
                bail!("truncated LC_CODE_SIGNATURE load command at offset {offset}");
            }
            let dataoff = read_le_u32(buf, offset + 8)? as usize;
            let datasize = read_le_u32(buf, offset + 12)? as usize;
            if dataoff
                .checked_add(datasize)
                .is_none_or(|end| end > buf.len())
            {
                bail!("LC_CODE_SIGNATURE region ({dataoff}..+{datasize}) extends past end of file");
            }
            return Ok((cputype, Some((dataoff, datasize))));
        }
        offset += cmdsize;
    }

    Ok((cputype, None))
}

fn is_code_directory_slot(slot_type: u32) -> bool {
    slot_type == CSSLOT_CODEDIRECTORY
        || (CSSLOT_ALTERNATE_CODEDIRECTORIES..CSSLOT_ALTERNATE_CODEDIRECTORY_LIMIT)
            .contains(&slot_type)
}

fn update_code_directory(code_bytes: &[u8], cd_blob: &mut [u8]) -> Result<()> {
    if cd_blob.len() < CS_CD_BASE_HEADER_SIZE {
        bail!("Mach-O CodeDirectory blob is truncated");
    }
    let magic = read_be_u32(cd_blob, 0)?;
    if magic != CSMAGIC_CODEDIRECTORY {
        bail!("unexpected CodeDirectory magic 0x{magic:08x}");
    }
    let cd_length = read_be_u32(cd_blob, 4)? as usize;
    if cd_length < CS_CD_BASE_HEADER_SIZE || cd_length > cd_blob.len() {
        bail!("invalid CodeDirectory length {cd_length}");
    }
    let version = read_be_u32(cd_blob, 8)?;
    let flags = read_be_u32(cd_blob, 12)?;
    if flags & CS_ADHOC == 0 {
        bail!(
            "Mach-O CodeDirectory is not ad-hoc signed (flags=0x{flags:08x}); \
             re-signing non-adhoc binaries in place is unsupported"
        );
    }

    let hash_offset = read_be_u32(cd_blob, 16)? as usize;
    let n_code_slots = read_be_u32(cd_blob, 28)? as usize;
    let code_limit_32 = read_be_u32(cd_blob, 32)? as usize;
    let hash_size = cd_blob[36] as usize;
    let hash_type = cd_blob[37];
    let page_size_shift = cd_blob[39];

    let expected_hash_size = match hash_type {
        CS_HASHTYPE_SHA256 => 32,
        CS_HASHTYPE_SHA256_TRUNCATED => 20,
        other => bail!("unsupported Mach-O CodeDirectory hash type {other}"),
    };
    if hash_size != expected_hash_size {
        bail!(
            "unexpected Mach-O CodeDirectory hash size {hash_size} for hash type {hash_type} \
             (expected {expected_hash_size})"
        );
    }

    let code_limit = if code_limit_32 != 0 {
        code_limit_32
    } else if version >= CS_CD_VERSION_CODE_LIMIT_64 && cd_length >= CS_CD_CODE_LIMIT_64_END {
        usize::try_from(read_be_u64(cd_blob, 56)?).context("Mach-O codeLimit64 overflows usize")?
    } else {
        0
    };
    if code_limit > code_bytes.len() {
        bail!(
            "Mach-O CodeDirectory codeLimit ({code_limit}) exceeds LC_CODE_SIGNATURE offset ({})",
            code_bytes.len()
        );
    }

    let hashes_len = n_code_slots
        .checked_mul(hash_size)
        .context("Mach-O CodeDirectory hash table size overflow")?;
    let hashes_end = hash_offset
        .checked_add(hashes_len)
        .context("Mach-O CodeDirectory hash table end overflow")?;
    if hashes_end > cd_length {
        bail!(
            "Mach-O CodeDirectory hash table ({hash_offset}..{hashes_end}) exceeds blob length \
             ({cd_length})"
        );
    }

    let page_size = if page_size_shift == 0 {
        code_limit.max(1)
    } else if page_size_shift > 24 {
        bail!("unsupported Mach-O CodeDirectory pageSize shift {page_size_shift}");
    } else {
        1usize << page_size_shift
    };

    for slot in 0..n_code_slots {
        let page_start = slot
            .checked_mul(page_size)
            .context("Mach-O page offset overflow")?;
        if page_start >= code_limit {
            bail!(
                "Mach-O CodeDirectory slot {slot} starts at {page_start} >= codeLimit {code_limit}"
            );
        }
        let page_end = page_start.saturating_add(page_size).min(code_limit);
        let digest = Sha256::digest(&code_bytes[page_start..page_end]);
        let dst_start = hash_offset + slot * hash_size;
        cd_blob[dst_start..dst_start + hash_size].copy_from_slice(&digest[..hash_size]);
    }

    Ok(())
}

/// If `buf` is a 64-bit little-endian Mach-O executable with an ad-hoc
/// `LC_CODE_SIGNATURE`, recomputes its `CS_CodeDirectory` SHA-256 page hashes
/// in place so macOS `amfi` accepts the patched binary.
///
/// Non-Mach-O binaries (such as ELF) and unsigned `x86_64` Mach-O binaries are
/// left untouched.
///
/// # Errors
///
/// Returns an error if `buf` is a universal/fat Mach-O binary, is an `arm64`
/// Mach-O binary missing `LC_CODE_SIGNATURE`, has a malformed signature
/// structure, or carries a non-adhoc (certificate-signed) `CodeDirectory`.
pub fn update_macho_adhoc_signature(buf: &mut [u8]) -> Result<()> {
    if buf.len() < 4 {
        return Ok(());
    }
    let magic = read_le_u32(buf, 0)?;
    if matches!(magic, FAT_MAGIC | FAT_CIGAM | FAT_MAGIC_64 | FAT_CIGAM_64) {
        bail!(
            "universal/fat Mach-O templates are unsupported; provide a thin 64-bit Mach-O binary"
        );
    }
    if magic != MH_MAGIC_64_LE {
        return Ok(());
    }

    let (cputype, sig_region) = find_code_signature_command(buf)?;
    let Some((dataoff, datasize)) = sig_region else {
        if cputype == CPU_TYPE_ARM64 {
            bail!(
                "Mach-O arm64 binary lacks LC_CODE_SIGNATURE; macOS Apple Silicon requires an \
                 ad-hoc code signature"
            );
        }
        return Ok(());
    };

    let (code_bytes, sig_tail) = buf.split_at_mut(dataoff);
    let sig_blob = &mut sig_tail[..datasize];
    if sig_blob.len() < 12 {
        bail!("Mach-O LC_CODE_SIGNATURE SuperBlob is truncated");
    }
    let super_magic = read_be_u32(sig_blob, 0)?;
    if super_magic != CSMAGIC_EMBEDDED_SIGNATURE {
        bail!("unexpected Mach-O SuperBlob magic 0x{super_magic:08x}");
    }
    let super_len = read_be_u32(sig_blob, 4)? as usize;
    if super_len < 12 || super_len > sig_blob.len() {
        bail!("invalid Mach-O SuperBlob length {super_len}");
    }
    let count = read_be_u32(sig_blob, 8)? as usize;
    let index_end = 12usize
        .checked_add(
            count
                .checked_mul(8)
                .context("Mach-O SuperBlob count overflow")?,
        )
        .context("Mach-O SuperBlob index table overflow")?;
    if index_end > super_len {
        bail!("Mach-O SuperBlob index table extends past SuperBlob length");
    }

    let mut cd_offsets = Vec::new();
    for idx in 0..count {
        let entry_off = 12 + idx * 8;
        let slot_type = read_be_u32(sig_blob, entry_off)?;
        let blob_off = read_be_u32(sig_blob, entry_off + 4)? as usize;
        if is_code_directory_slot(slot_type) {
            if blob_off >= super_len {
                bail!("Mach-O CodeDirectory offset {blob_off} exceeds SuperBlob length");
            }
            cd_offsets.push(blob_off);
        }
    }
    if cd_offsets.is_empty() {
        bail!("Mach-O LC_CODE_SIGNATURE contains no CodeDirectory blob");
    }

    for blob_off in cd_offsets {
        update_code_directory(code_bytes, &mut sig_blob[blob_off..super_len])?;
    }

    Ok(())
}
