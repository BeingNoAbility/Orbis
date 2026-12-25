//! Streaming `quick_xml` parsers for WebDAV `multistatus` listings and RFC 4331 quotas.

use percent_encoding::percent_decode_str;
use quick_xml::events::Event;
use quick_xml::Reader;

use super::url::{href_to_virtual_path, parse_http_date, same_path};
use crate::error::{CoreError, CoreResult};
use crate::models::StorageSpaceInfo;

/// Hard cap (1 MiB) on any single XML text field buffer to bound memory usage.
const MAX_XML_FIELD_BYTES: usize = 1024 * 1024;

/// One parsed `<response>` element of a WebDAV multistatus document.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct DavEntry {
    pub href: String,
    pub path: String,
    pub display_name: String,
    pub content_length: i64,
    pub modified_at: i64,
    pub etag: Option<String>,
    pub is_collection: bool,
}

/// Zero-allocation XML local-name byte slice after the final `:` namespace prefix.
#[inline]
fn local_name_bytes(raw: &[u8]) -> &[u8] {
    match raw.iter().rposition(|&b| b == b':') {
        Some(idx) => raw.get(idx + 1..).unwrap_or(raw),
        None => raw,
    }
}

/// Normalizes an XML tag name to its lowercased local name.
///
/// `D:response`, `d:response` and `lp1:response` all become `response`.
pub fn local_name(raw: &[u8]) -> String {
    String::from_utf8_lossy(local_name_bytes(raw)).to_ascii_lowercase()
}

/// Checks whether a `<status>` element inside a `<propstat>` block represents
/// a 2xx success status (or is omitted by minimal servers).
pub(super) fn is_ok_http_status(status_line: &str) -> bool {
    let trimmed = status_line.trim();
    trimmed.is_empty()
        || trimmed
            .split_whitespace()
            .nth(1)
            .and_then(|s| s.parse::<u16>().ok())
            .is_some_and(|code| (200..300).contains(&code))
}

/// Properties collected inside one `<propstat>` block until its `<status>` is checked.
#[derive(Debug, Default)]
struct PropstatScratch {
    display_name: Option<String>,
    content_length: Option<i64>,
    modified_at: Option<i64>,
    etag: Option<String>,
    is_collection: bool,
    status_line: String,
}

impl PropstatScratch {
    fn is_ok(&self) -> bool {
        is_ok_http_status(&self.status_line)
    }

    fn apply_to(self, entry: &mut DavEntry) {
        if let Some(name) = self.display_name.filter(|s| !s.is_empty()) {
            entry.display_name = name;
        }
        if let Some(len) = self.content_length {
            entry.content_length = len;
        }
        if let Some(ts) = self.modified_at.filter(|&v| v > 0) {
            entry.modified_at = ts;
        }
        if let Some(et) = self.etag.filter(|s| !s.is_empty()) {
            entry.etag = Some(et);
        }
        if self.is_collection {
            entry.is_collection = true;
        }
    }
}

fn push_bounded(buffer: &mut String, piece: &str) -> CoreResult<()> {
    if buffer.len().saturating_add(piece.len()) > MAX_XML_FIELD_BYTES {
        return Err(CoreError::Upstream {
            status: 502,
            message: "WebDAV XML field exceeded maximum safety size".to_string(),
        });
    }
    buffer.push_str(piece);
    Ok(())
}

/// Parses a WebDAV `multistatus` body with a streaming pull reader.
///
/// Only `<propstat>` blocks with a 2xx HTTP status (or omitted status) merge into
/// the resulting [`DavEntry`], preventing trailing `404 Not Found` propstats from
/// wiping valid properties like `displayname` or `getetag`.
pub fn parse_multistatus(
    xml: &str,
    base_path: &str,
    request_path: &str,
) -> CoreResult<Vec<DavEntry>> {
    let decoded_base = percent_decode_str(base_path)
        .decode_utf8_lossy()
        .to_string();
    parse_multistatus_inner(xml, &decoded_base, Some(request_path))
}

pub(super) fn parse_multistatus_inner(
    xml: &str,
    base_path: &str,
    exclude_request_path: Option<&str>,
) -> CoreResult<Vec<DavEntry>> {
    let mut reader = Reader::from_str(xml);
    // Keep trim_text(false) so XML entities such as `&amp;` between adjacent
    // text chunks preserve literal spaces (`Tom &amp; Jerry`).
    reader.config_mut().trim_text(false);

    let mut entries: Vec<DavEntry> = Vec::new();
    let mut current: Option<DavEntry> = None;
    let mut propstat: Option<PropstatScratch> = None;
    let mut capture: Option<&'static str> = None;
    let mut buffer = String::new();
    let mut buf = Vec::new();

    loop {
        match reader.read_event_into(&mut buf) {
            Ok(Event::Start(event)) => {
                let qname = event.name();
                let tag = local_name_bytes(qname.as_ref().as_bytes());
                if tag.eq_ignore_ascii_case(b"response") {
                    current = Some(DavEntry::default());
                    propstat = None;
                } else if tag.eq_ignore_ascii_case(b"propstat") {
                    propstat = Some(PropstatScratch::default());
                } else if tag.eq_ignore_ascii_case(b"href") {
                    capture = Some("href");
                } else if tag.eq_ignore_ascii_case(b"displayname") {
                    capture = Some("displayname");
                } else if tag.eq_ignore_ascii_case(b"getcontentlength") {
                    capture = Some("getcontentlength");
                } else if tag.eq_ignore_ascii_case(b"getlastmodified") {
                    capture = Some("getlastmodified");
                } else if tag.eq_ignore_ascii_case(b"getetag") {
                    capture = Some("getetag");
                } else if tag.eq_ignore_ascii_case(b"status") {
                    capture = Some("status");
                } else if tag.eq_ignore_ascii_case(b"collection") {
                    if let Some(ps) = propstat.as_mut() {
                        ps.is_collection = true;
                    } else if let Some(entry) = current.as_mut() {
                        entry.is_collection = true;
                    }
                }
                buffer.clear();
            }
            Ok(Event::Empty(event)) => {
                if local_name_bytes(event.name().as_ref().as_bytes())
                    .eq_ignore_ascii_case(b"collection")
                {
                    if let Some(ps) = propstat.as_mut() {
                        ps.is_collection = true;
                    } else if let Some(entry) = current.as_mut() {
                        entry.is_collection = true;
                    }
                }
            }
            Ok(Event::Text(event)) => {
                if capture.is_some() {
                    let raw = event.xml10_content();
                    let unescaped =
                        quick_xml::escape::unescape(raw.as_ref()).unwrap_or_else(|_| raw.clone());
                    push_bounded(&mut buffer, unescaped.as_ref())?;
                }
            }
            Ok(Event::GeneralRef(event)) => {
                if capture.is_some() {
                    if let Ok(Some(ch)) = event.resolve_char_ref() {
                        let mut tmp = [0u8; 4];
                        push_bounded(&mut buffer, ch.encode_utf8(&mut tmp))?;
                    } else {
                        let name = event.xml10_content();
                        if let Some(resolved) = quick_xml::escape::resolve_xml_entity(name.as_ref())
                        {
                            push_bounded(&mut buffer, resolved)?;
                        } else {
                            push_bounded(&mut buffer, "&")?;
                            push_bounded(&mut buffer, name.as_ref())?;
                            push_bounded(&mut buffer, ";")?;
                        }
                    }
                }
            }
            Ok(Event::CData(event)) => {
                if capture.is_some() {
                    push_bounded(&mut buffer, event.xml10_content().as_ref())?;
                }
            }
            Ok(Event::End(event)) => {
                let qname = event.name();
                let tag = local_name_bytes(qname.as_ref().as_bytes());
                if tag.eq_ignore_ascii_case(b"href")
                    || tag.eq_ignore_ascii_case(b"displayname")
                    || tag.eq_ignore_ascii_case(b"getcontentlength")
                    || tag.eq_ignore_ascii_case(b"getlastmodified")
                    || tag.eq_ignore_ascii_case(b"getetag")
                    || tag.eq_ignore_ascii_case(b"status")
                {
                    if let Some(field) = capture {
                        let trimmed = buffer.trim().to_string();
                        match field {
                            "href" => {
                                if let Some(entry) = current.as_mut() {
                                    if entry.href.is_empty() {
                                        entry.href = trimmed;
                                    }
                                }
                            }
                            "status" => {
                                if let Some(ps) = propstat.as_mut() {
                                    ps.status_line = trimmed;
                                }
                            }
                            "displayname" => {
                                let raw_name = buffer.trim_matches(['\r', '\n']);
                                let decoded =
                                    percent_decode_str(raw_name).decode_utf8_lossy().to_string();
                                if let Some(ps) = propstat.as_mut() {
                                    ps.display_name = Some(decoded);
                                } else if let Some(entry) = current.as_mut() {
                                    entry.display_name = decoded;
                                }
                            }
                            "getcontentlength" => {
                                if let Ok(len) = trimmed.parse::<i64>() {
                                    if let Some(ps) = propstat.as_mut() {
                                        ps.content_length = Some(len);
                                    } else if let Some(entry) = current.as_mut() {
                                        entry.content_length = len;
                                    }
                                }
                            }
                            "getlastmodified" => {
                                let ts = parse_http_date(&trimmed);
                                if let Some(ps) = propstat.as_mut() {
                                    ps.modified_at = Some(ts);
                                } else if let Some(entry) = current.as_mut() {
                                    entry.modified_at = ts;
                                }
                            }
                            "getetag" => {
                                let et = if trimmed.is_empty() {
                                    None
                                } else {
                                    Some(trimmed)
                                };
                                if let Some(ps) = propstat.as_mut() {
                                    ps.etag = et;
                                } else if let Some(entry) = current.as_mut() {
                                    entry.etag = et;
                                }
                            }
                            _ => {}
                        }
                    }
                    capture = None;
                    buffer.clear();
                } else if tag.eq_ignore_ascii_case(b"propstat") {
                    if let (Some(ps), Some(entry)) = (propstat.take(), current.as_mut()) {
                        if ps.is_ok() {
                            ps.apply_to(entry);
                        }
                    }
                } else if tag.eq_ignore_ascii_case(b"response") {
                    if let Some(mut entry) = current.take() {
                        entry.path = href_to_virtual_path(&entry.href, base_path);
                        let is_self = exclude_request_path
                            .is_some_and(|req_path| same_path(&entry.path, req_path));
                        if !is_self {
                            entries.push(entry);
                        }
                    }
                }
            }
            Ok(Event::Eof) => break,
            Ok(_) => {}
            Err(e) => {
                return Err(CoreError::Upstream {
                    status: 0,
                    message: format!("malformed WebDAV multistatus XML: {e}"),
                })
            }
        }
        buf.clear();
    }

    Ok(entries)
}

/// Parses RFC 4331 `DAV:quota-available-bytes` and `DAV:quota-used-bytes` from a
/// `PROPFIND` `Depth: 0` multistatus XML response (ignoring non-2xx propstats).
pub(super) fn parse_webdav_quota(xml: &str) -> Option<StorageSpaceInfo> {
    let mut reader = Reader::from_str(xml);
    reader.config_mut().trim_text(false);
    let mut buf = Vec::new();
    let mut capture: Option<&'static str> = None;
    let mut buffer = String::new();

    let mut propstat_status = String::new();
    let mut propstat_avail: Option<i64> = None;
    let mut propstat_used: Option<i64> = None;

    let mut available: Option<i64> = None;
    let mut used: Option<i64> = None;

    loop {
        match reader.read_event_into(&mut buf) {
            Ok(Event::Start(event)) => {
                let qname = event.name();
                let tag = local_name_bytes(qname.as_ref().as_bytes());
                if tag.eq_ignore_ascii_case(b"propstat") {
                    propstat_status.clear();
                    propstat_avail = None;
                    propstat_used = None;
                } else if tag.eq_ignore_ascii_case(b"quota-available-bytes") {
                    capture = Some("avail");
                } else if tag.eq_ignore_ascii_case(b"quota-used-bytes") {
                    capture = Some("used");
                } else if tag.eq_ignore_ascii_case(b"status") {
                    capture = Some("status");
                }
                buffer.clear();
            }
            Ok(Event::Text(event)) => {
                if capture.is_some() {
                    let raw = event.xml10_content();
                    if push_bounded(&mut buffer, raw.as_ref()).is_err() {
                        return None;
                    }
                }
            }
            Ok(Event::End(event)) => {
                let qname = event.name();
                let tag = local_name_bytes(qname.as_ref().as_bytes());
                if tag.eq_ignore_ascii_case(b"quota-available-bytes")
                    || tag.eq_ignore_ascii_case(b"quota-used-bytes")
                    || tag.eq_ignore_ascii_case(b"status")
                {
                    if let Some(field) = capture.take() {
                        let val = buffer.trim();
                        match field {
                            "avail" => {
                                if let Ok(n) = val.parse::<i64>() {
                                    if n >= 0 {
                                        propstat_avail = Some(n);
                                    }
                                }
                            }
                            "used" => {
                                if let Ok(n) = val.parse::<i64>() {
                                    if n >= 0 {
                                        propstat_used = Some(n);
                                    }
                                }
                            }
                            "status" => propstat_status = val.to_string(),
                            _ => {}
                        }
                    }
                    buffer.clear();
                } else if tag.eq_ignore_ascii_case(b"propstat")
                    && is_ok_http_status(&propstat_status)
                {
                    if propstat_avail.is_some() {
                        available = propstat_avail;
                    }
                    if propstat_used.is_some() {
                        used = propstat_used;
                    }
                }
            }
            Ok(Event::Eof) => break,
            Ok(_) => {}
            Err(_) => return None,
        }
        buf.clear();
    }

    let (Some(free_bytes), Some(used_bytes)) = (available, used) else {
        return None;
    };
    let total_bytes = used_bytes.saturating_add(free_bytes);
    if total_bytes <= 0 {
        return None;
    }
    Some(StorageSpaceInfo {
        total_bytes,
        used_bytes,
        free_bytes,
        is_aggregated: false,
        mount_count: 1,
    })
}
