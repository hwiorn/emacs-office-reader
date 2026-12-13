//! Kindle containers: what a file is before anything reads it.
//!
//! A Mobipocket/Kindle book is a Palm database (PDB): a 78-byte header with
//! the type and creator at offset 60 ("BOOKMOBI"), a table of records, and
//! record 0 holding the PalmDOC header, the MOBI header and the EXTH
//! metadata. Print Replica books (AZW4) are the same container whose text
//! is the "%MOP" structure around a PDF. KFX starts with "CONT", or with
//! the DRMION marker when it is DRM-wrapped; Topaz starts with "TPZ".
//! Nothing here decrypts anything: protected files are named and refused.

/// What a Kindle container holds.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Format {
    /// Mobipocket / KF6 (MOBI, PRC, old AZW).
    Mobi,
    /// KF8 (AZW3, KF8).
    Azw3,
    /// Print Replica (AZW4): a PDF inside the Palm database.
    PrintReplica,
    /// KFX (plain "CONT" container, or the DRMION wrapper).
    Kfx,
    /// Topaz (AZW1, TPZ).
    Topaz,
}

/// The result of [`sniff`].
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Sniff {
    pub format: Format,
    /// The name of the DRM scheme that protects the file, `None` when it is not protected.
    pub drm: Option<&'static str>,
}

const DRMION: &[u8] = b"\xeaDRMION\xee";
const MOBI_DRM: &str = "Mobipocket encryption";

/// The refusal for DRM scheme `scheme`; every module words it the same way.
pub fn drm_message(scheme: &str) -> String {
    format!("DRM-protected ({scheme}); office-reader does not remove DRM")
}

/// Why the file is refused, `None` when it can be read (MOBI, AZW3 without DRM).
/// A print replica is readable but only as a PDF, so it is not refused here.
pub fn refusal(sniff: &Sniff) -> Option<String> {
    match (sniff.drm, sniff.format) {
        (Some(scheme), _) => Some(drm_message(scheme)),
        (None, Format::Kfx) => Some("KFX is not supported; convert it to EPUB or AZW3 first".to_string()),
        _ => None,
    }
}

fn be16(b: &[u8], at: usize) -> Option<usize> {
    Some(u16::from_be_bytes(b.get(at..at + 2)?.try_into().ok()?) as usize)
}

fn be32(b: &[u8], at: usize) -> Option<usize> {
    Some(u32::from_be_bytes(b.get(at..at + 4)?.try_into().ok()?) as usize)
}

/// A parsed Palm database: the byte range of every record.
struct Pdb<'a> {
    bytes: &'a [u8],
    offsets: Vec<usize>,
}

impl<'a> Pdb<'a> {
    fn parse(bytes: &'a [u8]) -> Option<Self> {
        if bytes.get(60..68)? != b"BOOKMOBI" {
            return None;
        }
        let count = be16(bytes, 76)?;
        if count < 1 || bytes.len() < 78 + 8 * count {
            return None;
        }
        let offsets: Vec<usize> = (0..count).map(|i| be32(bytes, 78 + 8 * i)).collect::<Option<_>>()?;
        let ordered = offsets.windows(2).all(|w| w[0] <= w[1]);
        (ordered && offsets[count - 1] <= bytes.len() && offsets[0] >= 78 + 8 * count).then_some(Pdb { bytes, offsets })
    }

    fn record(&self, i: usize) -> Option<&'a [u8]> {
        let start = *self.offsets.get(i)?;
        let end = self.offsets.get(i + 1).copied().unwrap_or(self.bytes.len());
        self.bytes.get(start..end)
    }
}

/// The PalmDOC and MOBI header fields of record 0 that decide what the file is.
struct Header {
    compression: usize,
    text_length: usize,
    text_records: usize,
    crypto: usize,
    version: usize,
}

fn header(pdb: &Pdb) -> Option<Header> {
    let r0 = pdb.record(0)?;
    if r0.get(16..20)? != b"MOBI" {
        return None;
    }
    Some(Header {
        compression: be16(r0, 0)?,
        text_length: be32(r0, 4)?,
        text_records: be16(r0, 8)?,
        crypto: be16(r0, 12)?,
        version: be32(r0, 36)?,
    })
}

/// PalmDOC (LZ77) decompression of one text record.
pub fn palmdoc_decompress(data: &[u8]) -> Result<Vec<u8>, String> {
    let mut out: Vec<u8> = Vec::with_capacity(data.len() * 2);
    let mut i = 0;
    while i < data.len() {
        let c = data[i];
        i += 1;
        match c {
            0 | 9..=0x7f => out.push(c),
            1..=8 => {
                let run = data.get(i..i + c as usize).ok_or("PalmDOC literal run past the end of the record")?;
                out.extend(run);
                i += c as usize;
            }
            0x80..=0xbf => {
                let next = *data.get(i).ok_or("PalmDOC back reference past the end of the record")?;
                i += 1;
                let pair = (((c as usize) << 8) | next as usize) & 0x3fff;
                let (distance, length) = (pair >> 3, (pair & 7) + 3);
                if distance == 0 || distance > out.len() {
                    return Err("PalmDOC back reference before the start of the text".to_string());
                }
                for _ in 0..length {
                    out.push(out[out.len() - distance]);
                }
            }
            0xc0..=0xff => {
                out.push(b' ');
                out.push(c ^ 0x80);
            }
        }
    }
    Ok(out)
}

/// The text of record `i` (1-based text record index), decompressed.
fn text_record(pdb: &Pdb, h: &Header, i: usize) -> Option<Vec<u8>> {
    let raw = pdb.record(i)?;
    match h.compression {
        1 => Some(raw.to_vec()),
        2 => palmdoc_decompress(raw).ok(),
        _ => None,
    }
}

/// Identify a Kindle container by its first bytes and, for a Palm database, its headers.
/// `None` when the bytes are not one (an EPUB, a PDF, a truncated file).
pub fn sniff(bytes: &[u8]) -> Option<Sniff> {
    if bytes.starts_with(DRMION) {
        return Some(Sniff { format: Format::Kfx, drm: Some("Amazon DRMION") });
    }
    if bytes.starts_with(b"TPZ") && bytes.get(3).is_some_and(u8::is_ascii_digit) {
        return Some(Sniff { format: Format::Topaz, drm: Some("Amazon Topaz") });
    }
    if bytes.starts_with(b"CONT") && matches!(bytes.get(4..6), Some([1 | 2, 0])) {
        return Some(Sniff { format: Format::Kfx, drm: None });
    }
    let pdb = Pdb::parse(bytes)?;
    let h = header(&pdb)?;
    let drm = (h.crypto != 0).then_some(MOBI_DRM);
    let replica = drm.is_none()
        && text_record(&pdb, &h, 1).is_some_and(|text| text.starts_with(b"%MOP"));
    let format = if replica {
        Format::PrintReplica
    } else if h.version >= 8 {
        Format::Azw3
    } else {
        Format::Mobi
    };
    Some(Sniff { format, drm })
}

/// The PDF inside a Print Replica book.
pub fn print_replica_pdf(bytes: &[u8]) -> Result<Vec<u8>, String> {
    let sniffed = sniff(bytes).ok_or("not a Kindle Print Replica (AZW4): not a Kindle container")?;
    if let Some(scheme) = sniffed.drm {
        return Err(drm_message(scheme));
    }
    if sniffed.format != Format::PrintReplica {
        return Err("not a Kindle Print Replica (AZW4): the book has no embedded PDF".to_string());
    }
    let pdb = Pdb::parse(bytes).ok_or("corrupt Palm database")?;
    let h = header(&pdb).ok_or("corrupt MOBI header")?;
    let mut text = Vec::new();
    for i in 1..=h.text_records {
        text.extend(text_record(&pdb, &h, i).ok_or_else(|| format!("cannot read text record {i}"))?);
    }
    text.truncate(h.text_length.max(1));
    let corrupt = || "corrupt Print Replica table".to_string();
    let tables = be32(&text, 4).ok_or_else(corrupt)?;
    let index = tables.checked_mul(4).and_then(|n| n.checked_add(8)).ok_or_else(corrupt)?;
    if be32(&text, 8).ok_or_else(corrupt)? < 1 {
        return Err("the Print Replica book has no PDF section".to_string());
    }
    let offset = be32(&text, index).ok_or_else(corrupt)?;
    let length = be32(&text, index + 4).ok_or_else(corrupt)?;
    let end = offset.checked_add(length).ok_or_else(corrupt)?;
    let pdf = text.get(offset..end).ok_or_else(corrupt)?;
    if !pdf.starts_with(b"%PDF") {
        return Err("the Print Replica section is not a PDF".to_string());
    }
    Ok(pdf.to_vec())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A PDB with the given records; record 0 is `records[0]`.
    fn pdb(kind_creator: &[u8; 8], records: &[Vec<u8>]) -> Vec<u8> {
        let mut out = vec![0u8; 78];
        out[..4].copy_from_slice(b"test");
        out[60..68].copy_from_slice(kind_creator);
        out[76..78].copy_from_slice(&(records.len() as u16).to_be_bytes());
        let mut offset = 78 + 8 * records.len() + 2;
        let mut table = Vec::new();
        for (i, r) in records.iter().enumerate() {
            table.extend_from_slice(&(offset as u32).to_be_bytes());
            table.extend_from_slice(&[0, 0, 0, i as u8]);
            offset += r.len();
        }
        out.extend(table);
        out.extend([0, 0]);
        for r in records {
            out.extend(r);
        }
        out
    }

    /// Record 0: PalmDOC header (compression, text length, text records,
    /// record size, crypto) plus a MOBI header of the given file version.
    fn record0(compression: u16, text_len: u32, text_records: u16, crypto: u16, version: u32) -> Vec<u8> {
        let mut r = vec![0u8; 16 + 232];
        r[0..2].copy_from_slice(&compression.to_be_bytes());
        r[4..8].copy_from_slice(&text_len.to_be_bytes());
        r[8..10].copy_from_slice(&text_records.to_be_bytes());
        r[10..12].copy_from_slice(&4096u16.to_be_bytes());
        r[12..14].copy_from_slice(&crypto.to_be_bytes());
        r[16..20].copy_from_slice(b"MOBI");
        r[20..24].copy_from_slice(&232u32.to_be_bytes());
        r[36..40].copy_from_slice(&version.to_be_bytes());
        r
    }

    fn book(crypto: u16, version: u32) -> Vec<u8> {
        pdb(b"BOOKMOBI", &[record0(1, 5, 1, crypto, version), b"hello".to_vec()])
    }

    #[test]
    fn a_mobi_6_book_is_mobi() {
        let s = sniff(&book(0, 6)).unwrap();
        assert_eq!((s.format, s.drm), (Format::Mobi, None));
    }

    #[test]
    fn a_version_8_book_is_azw3() {
        let s = sniff(&book(0, 8)).unwrap();
        assert_eq!((s.format, s.drm), (Format::Azw3, None));
    }

    #[test]
    fn the_encryption_field_marks_drm() {
        assert_eq!(sniff(&book(1, 6)).unwrap().drm, Some("Mobipocket encryption"));
        assert_eq!(sniff(&book(2, 6)).unwrap().drm, Some("Mobipocket encryption"));
        assert_eq!(sniff(&book(2, 8)).unwrap().drm, Some("Mobipocket encryption"));
    }

    #[test]
    fn a_mop_text_record_makes_a_print_replica() {
        let mut text = b"%MOP".to_vec();
        text.extend([0; 12]);
        let file = pdb(b"BOOKMOBI", &[record0(1, text.len() as u32, 1, 0, 6), text]);
        assert_eq!(sniff(&file).unwrap().format, Format::PrintReplica);
    }

    #[test]
    fn kfx_containers_and_drmion_wrappers() {
        let mut kfx = b"CONT".to_vec();
        kfx.extend([2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
        let s = sniff(&kfx).unwrap();
        assert_eq!((s.format, s.drm), (Format::Kfx, None));

        let mut wrapped = b"\xeaDRMION\xee".to_vec();
        wrapped.extend([0; 32]);
        let s = sniff(&wrapped).unwrap();
        assert_eq!((s.format, s.drm), (Format::Kfx, Some("Amazon DRMION")));
    }

    #[test]
    fn topaz_is_always_drm() {
        let s = sniff(b"TPZ0\x03\x00\x00\x00").unwrap();
        assert_eq!((s.format, s.drm), (Format::Topaz, Some("Amazon Topaz")));
    }

    #[test]
    fn other_bytes_are_not_a_kindle_container() {
        assert_eq!(sniff(b"PK\x03\x04 a zip"), None);
        assert_eq!(sniff(b"<?xml version='1.0'?>"), None);
        assert_eq!(sniff(b""), None);
        assert_eq!(sniff(&pdb(b"TEXtREAd", &[vec![0; 20], vec![1; 4]])), None);
    }

    #[test]
    fn a_truncated_palm_database_is_not_misread() {
        let file = book(0, 6);
        for cut in [10, 61, 77, 78, 90] {
            assert_eq!(sniff(&file[..cut]), None, "cut at {cut}");
        }
    }

    #[test]
    fn refusals_name_the_scheme_or_the_format() {
        let drm = sniff(&book(2, 6)).unwrap();
        assert_eq!(
            refusal(&drm).unwrap(),
            "DRM-protected (Mobipocket encryption); office-reader does not remove DRM"
        );
        let kfx = sniff(b"CONT\x02\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00").unwrap();
        assert_eq!(refusal(&kfx).unwrap(), "KFX is not supported; convert it to EPUB or AZW3 first");
        let topaz = sniff(b"TPZ0\x03\x00\x00\x00").unwrap();
        assert_eq!(
            refusal(&topaz).unwrap(),
            "DRM-protected (Amazon Topaz); office-reader does not remove DRM"
        );
        assert_eq!(refusal(&sniff(&book(0, 6)).unwrap()), None);
        assert_eq!(refusal(&sniff(&book(0, 8)).unwrap()), None);
    }

    /// The "%MOP" structure: one table with one section, the PDF.
    fn mop(pdf: &[u8]) -> Vec<u8> {
        let mut text = b"%MOP".to_vec();
        text.extend(1u32.to_be_bytes());
        text.extend(1u32.to_be_bytes());
        let offset = 8 + 4 + 8;
        text.extend((offset as u32).to_be_bytes());
        text.extend((pdf.len() as u32).to_be_bytes());
        text.extend(pdf);
        text
    }

    #[test]
    fn the_print_replica_pdf_is_extracted() {
        let pdf = b"%PDF-1.4\n1 0 obj<<>>endobj\n%%EOF\n";
        let text = mop(pdf);
        let file = pdb(b"BOOKMOBI", &[record0(1, text.len() as u32, 1, 0, 6), text]);
        assert_eq!(print_replica_pdf(&file).unwrap(), pdf);
    }

    #[test]
    fn a_pdf_spread_over_several_text_records_is_joined() {
        let pdf: Vec<u8> = b"%PDF-1.4\n".iter().chain(&[b'x'; 5000]).chain(b"\n%%EOF\n").copied().collect();
        let text = mop(&pdf);
        let (a, b) = text.split_at(4096);
        let file = pdb(
            b"BOOKMOBI",
            &[record0(1, text.len() as u32, 2, 0, 6), a.to_vec(), b.to_vec()],
        );
        assert_eq!(print_replica_pdf(&file).unwrap(), pdf);
    }

    #[test]
    fn palmdoc_compressed_print_replicas_are_inflated() {
        let pdf = b"%PDF-1.4\n%%EOF\n";
        let text = mop(pdf);
        let compressed = palmdoc_literal(&text);
        let file = pdb(
            b"BOOKMOBI",
            &[record0(2, text.len() as u32, 1, 0, 6), compressed],
        );
        assert_eq!(sniff(&file).unwrap().format, Format::PrintReplica);
        assert_eq!(print_replica_pdf(&file).unwrap(), pdf);
    }

    /// PalmDOC data that spells `data` with literal runs and one back reference.
    fn palmdoc_literal(data: &[u8]) -> Vec<u8> {
        let mut out = Vec::new();
        for chunk in data.chunks(8) {
            out.push(chunk.len() as u8);
            out.extend(chunk);
        }
        out
    }

    #[test]
    fn palmdoc_back_references_and_spaces_decode() {
        // "abc", a copy of 3 bytes from distance 3, then 0xC1 = space + 'A'.
        let packed = [b'a', b'b', b'c', 0x80, 0x18, 0xc1];
        assert_eq!(palmdoc_decompress(&packed).unwrap(), b"abcabc A".to_vec());
    }

    #[test]
    fn palmdoc_literal_runs_and_bad_references() {
        assert_eq!(palmdoc_decompress(&[3, b'x', b'y', b'z']).unwrap(), b"xyz".to_vec());
        assert!(palmdoc_decompress(&[0x80, 0x18]).is_err(), "copy before any output");
        assert!(palmdoc_decompress(&[5, b'x']).is_err(), "literal run past the end");
    }

    #[test]
    fn a_book_that_is_not_a_print_replica_has_no_pdf() {
        let err = print_replica_pdf(&book(0, 6)).unwrap_err();
        assert!(err.contains("not a Kindle Print Replica"), "{err}");
    }

    #[test]
    fn an_encrypted_print_replica_is_refused_before_extraction() {
        let text = mop(b"%PDF-1.4\n");
        let file = pdb(b"BOOKMOBI", &[record0(1, text.len() as u32, 1, 2, 6), text]);
        let err = print_replica_pdf(&file).unwrap_err();
        assert_eq!(err, "DRM-protected (Mobipocket encryption); office-reader does not remove DRM");
    }

    #[test]
    fn corrupt_print_replica_tables_are_errors_not_panics() {
        let mut text = b"%MOP".to_vec();
        text.extend(0xffff_ffffu32.to_be_bytes());
        text.extend([0; 8]);
        let file = pdb(b"BOOKMOBI", &[record0(1, text.len() as u32, 1, 0, 6), text]);
        assert!(print_replica_pdf(&file).is_err());

        let mut text = mop(b"%PDF-1.4\n");
        text[16..20].copy_from_slice(&0x7fff_ffffu32.to_be_bytes());
        let file = pdb(b"BOOKMOBI", &[record0(1, text.len() as u32, 1, 0, 6), text]);
        assert!(print_replica_pdf(&file).is_err());
    }
}
