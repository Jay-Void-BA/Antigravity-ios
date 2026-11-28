// SPDX-License-Identifier: GPL-3.0-only
#![cfg_attr(not(test), no_std)]

use core::slice;

const END: u32 = 0x0605_4b50;
const CENTRAL: u32 = 0x0201_4b50;
const LOCAL: u32 = 0x0403_4b50;

#[repr(C)]
pub struct ZipDirectory {
    start: usize,
    end: usize,
    count: u32,
}

#[repr(C)]
pub struct ZipEntry {
    name_start: usize,
    name_len: usize,
    data_start: usize,
    compressed_size: usize,
    uncompressed_size: usize,
    next: usize,
    method: u32,
    crc: u32,
}

fn u16_at(data: &[u8], at: usize) -> Option<u16> {
    Some(u16::from_le_bytes(data.get(at..at.checked_add(2)?)?.try_into().ok()?))
}

fn u32_at(data: &[u8], at: usize) -> Option<u32> {
    Some(u32::from_le_bytes(data.get(at..at.checked_add(4)?)?.try_into().ok()?))
}

fn find_directory(data: &[u8]) -> Option<ZipDirectory> {
    const END_LENGTH: usize = 22;
    let last = data.len().checked_sub(END_LENGTH)?;
    let earliest = last.saturating_sub(u16::MAX as usize);
    for at in (earliest..=last).rev() {
        let end = &data[at..];
        if u32_at(end, 0)? != END || u16_at(end, 20)? as usize != end.len() - END_LENGTH {
            continue;
        }
        let count = u16_at(end, 10)?;
        let size = u32_at(end, 12)? as usize;
        let start = u32_at(end, 16)? as usize;
        // Bundled archives use single-volume ZIP32.
        if u16_at(end, 4)? != 0 || u16_at(end, 6)? != 0 || u16_at(end, 8)? != count
            || count == u16::MAX
            || start.checked_add(size)? != at
            || (count as usize) * 46 > size
        {
            return None;
        }
        return Some(ZipDirectory { start, end: at, count: u32::from(count) });
    }
    None
}

fn valid_name(name: &[u8]) -> bool {
    let path = name.strip_suffix(b"/").unwrap_or(name);
    core::str::from_utf8(name).is_ok()
        && !path.iter().any(|&byte| byte == 0 || byte == b'\\')
        && path.split(|&byte| byte == b'/')
            .all(|part| !part.is_empty() && part != b"." && part != b"..")
}

fn read_entry(data: &[u8], cursor: usize, directory_start: usize, directory_end: usize) -> Option<ZipEntry> {
    if cursor < directory_start || directory_end > data.len() {
        return None;
    }
    let header = data.get(cursor..directory_end)?;
    if u32_at(header, 0)? != CENTRAL || u16_at(header, 34)? != 0 {
        return None;
    }
    let flags = u16_at(header, 8)?;
    let method = u16_at(header, 10)?;
    let crc = u32_at(header, 16)?;
    let compressed_size = u32_at(header, 20)? as usize;
    let uncompressed_size = u32_at(header, 24)? as usize;
    let name_len = u16_at(header, 28)? as usize;
    let extra_len = u16_at(header, 30)? as usize;
    let comment_len = u16_at(header, 32)? as usize;
    let local_at = u32_at(header, 42)? as usize;
    if flags & 0x2041 != 0 || !matches!(method, 0 | 8)
        || (method == 0 && compressed_size != uncompressed_size)
    {
        return None;
    }
    let name_start = cursor.checked_add(46)?;
    let name_end = name_start.checked_add(name_len)?;
    let next = name_end.checked_add(extra_len + comment_len)?;
    if next > directory_end {
        return None;
    }
    let name = data.get(name_start..name_end)?;
    if !valid_name(name) || (name.ends_with(b"/") && uncompressed_size != 0) {
        return None;
    }

    let local = data.get(local_at..directory_start)?;
    if u32_at(local, 0)? != LOCAL || u16_at(local, 6)? != flags || u16_at(local, 8)? != method
        || u16_at(local, 26)? as usize != name_len
        || local.get(30..30 + name_len)? != name
    {
        return None;
    }
    if flags & 8 == 0 && (u32_at(local, 14)? != crc
        || u32_at(local, 18)? as usize != compressed_size
        || u32_at(local, 22)? as usize != uncompressed_size)
    {
        return None;
    }
    let data_start = local_at.checked_add(30 + name_len + u16_at(local, 28)? as usize)?;
    if data_start.checked_add(compressed_size)? > directory_start {
        return None;
    }
    Some(ZipEntry {
        name_start, name_len, data_start, compressed_size, uncompressed_size, next,
        method: u32::from(method), crc,
    })
}

#[no_mangle]
pub unsafe extern "C" fn agy_zip_directory(bytes: *const u8, len: usize, out: *mut ZipDirectory) -> i32 {
    if bytes.is_null() || out.is_null() || len > isize::MAX as usize {
        return 0;
    }
    // The caller owns the archive and result storage for this call.
    let data = unsafe { slice::from_raw_parts(bytes, len) };
    let Some(directory) = find_directory(data) else { return 0 };
    unsafe { out.write(directory) };
    1
}

#[no_mangle]
pub unsafe extern "C" fn agy_zip_entry(
    bytes: *const u8, len: usize, cursor: usize, start: usize, end: usize, out: *mut ZipEntry,
) -> i32 {
    if bytes.is_null() || out.is_null() || len > isize::MAX as usize {
        return 0;
    }
    let data = unsafe { slice::from_raw_parts(bytes, len) };
    let Some(entry) = read_entry(data, cursor, start, end) else { return 0 };
    unsafe { out.write(entry) };
    1
}

#[cfg(not(test))]
#[panic_handler]
fn panic(_: &core::panic::PanicInfo<'_>) -> ! {
    extern "C" { fn abort() -> !; }
    unsafe { abort() }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_guest_names_without_normalizing_them() {
        for name in ["alpine-rootfs/data/目录/", "alpine-rootfs/data/a..b", "meta.db"] {
            assert!(valid_name(name.as_bytes()));
        }
        for name in ["", "/", "/root", "data//file", "data/./file", "data/../file", "data\\file", "data/\0file"] {
            assert!(!valid_name(name.as_bytes()));
        }
        assert!(!valid_name(&[0xff]));
    }

    #[test]
    fn handles_short_archives_and_a_commented_end_record() {
        let mut archive = [0u8; 27];
        archive[..4].copy_from_slice(&END.to_le_bytes());
        archive[20] = 5;
        archive[22..].copy_from_slice(b"hello");
        let found = find_directory(&archive).unwrap();
        assert_eq!((found.start, found.end, found.count), (0, 0, 0));
        for len in 0..27 {
            assert!(find_directory(&archive[..len]).is_none());
        }
        assert!(read_entry(&archive, usize::MAX, 0, archive.len()).is_none());
    }
}
