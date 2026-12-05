//! Windows Explorer-style natural + locale-aware directory sorting powered by
//! ICU4X (`icu_collator`).
//!
//! - Numeric sequences are compared by numeric value (`EP2` < `EP10`, `第2集` < `第10集`).
//! - Chinese locales (`zh`, `zh-CN`, `zh-Hans`, …) default to Pinyin collation
//!   (`zh-u-co-pinyin`), matching Windows Explorer's Chinese sort order.
//! - Other locales (`ja`, `ko`, `de-DE`, `fr-FR`, `en-US`, …) follow their
//!   native CLDR collation conventions automatically.
//! - Directories always float to the top in both ascending and descending modes.

use std::cmp::Ordering;

use icu_collator::options::{CollatorOptions, Strength};
use icu_collator::preferences::CollationNumericOrdering;
use icu_collator::{Collator, CollatorBorrowed, CollatorPreferences};
use icu_locale_core::Locale;

use crate::models::FileEntry;

/// Normalizes a BCP-47 locale tag so Chinese defaults to Pinyin collation
/// unless the caller explicitly requested another `-u-co-` collation (such as
/// `zh-u-co-stroke`).
pub fn normalize_locale_tag(raw: Option<&str>) -> String {
    let trimmed = raw.unwrap_or("").trim().replace('_', "-");
    if trimmed.is_empty() {
        return "zh-u-co-pinyin".to_string();
    }
    let lower = trimmed.to_ascii_lowercase();
    if (lower == "zh" || lower.starts_with("zh-")) && !lower.contains("-u-co-") {
        return "zh-u-co-pinyin".to_string();
    }
    trimmed
}

/// Builds an ICU4X collator with natural numeric ordering enabled.
fn build_collator(locale_tag: Option<&str>) -> CollatorBorrowed<'static> {
    let normalized = normalize_locale_tag(locale_tag);
    let locale = Locale::try_from_str(&normalized)
        .or_else(|_| Locale::try_from_str("zh-u-co-pinyin"))
        .unwrap_or(Locale::UNKNOWN);

    let mut prefs: CollatorPreferences = locale.into();
    prefs.numeric_ordering = Some(CollationNumericOrdering::True);

    let mut options = CollatorOptions::default();
    options.strength = Some(Strength::Secondary);

    Collator::try_new(prefs, options).unwrap_or_else(|_| {
        let mut fallback_prefs = CollatorPreferences::default();
        fallback_prefs.numeric_ordering = Some(CollationNumericOrdering::True);
        Collator::try_new(fallback_prefs, options).expect("default ICU4X collator must initialize")
    })
}

/// Sorts `entries` in place using Windows Explorer semantics:
/// directories always first, then locale-aware natural comparison.
pub fn sort_entries_in_place(
    entries: &mut [FileEntry],
    sort_by: &str,
    ascending: bool,
    locale_tag: Option<&str>,
) {
    if entries.len() <= 1 {
        return;
    }
    let collator = build_collator(locale_tag);
    let key = sort_by.trim().to_ascii_lowercase();

    entries.sort_by(|a, b| {
        // Directories always float to the top in both directions.
        if a.is_dir != b.is_dir {
            return if a.is_dir {
                Ordering::Less
            } else {
                Ordering::Greater
            };
        }

        let name_cmp = || {
            collator
                .compare(&a.name, &b.name)
                .then_with(|| a.name.cmp(&b.name))
        };

        let cmp = match key.as_str() {
            "size" => a.size.cmp(&b.size).then_with(name_cmp),
            "modified" | "modified_at" | "modifiedat" => {
                a.modified_at.cmp(&b.modified_at).then_with(name_cmp)
            }
            _ => name_cmp(),
        };

        if ascending {
            cmp
        } else {
            cmp.reverse()
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::models::FileType;

    fn file(name: &str, is_dir: bool, size: i64, modified_at: i64) -> FileEntry {
        FileEntry {
            name: name.to_string(),
            path: format!("/{name}"),
            is_dir,
            size,
            modified_at,
            file_type: if is_dir {
                FileType::Directory
            } else {
                FileType::Other
            },
            thumb_url: None,
            etag: None,
            sign: None,
        }
    }

    #[test]
    fn chinese_pinyin_and_natural_numbers_match_windows_explorer() {
        let mut entries = vec![
            file("张三.txt", false, 10, 1),
            file("阿狸.txt", false, 10, 1),
            file("北京.mkv", false, 10, 1),
            file("上海.mkv", false, 10, 1),
            file("成都.mkv", false, 10, 1),
            file("第10集.mp4", false, 10, 1),
            file("第2集.mp4", false, 10, 1),
            file("第1集.mp4", false, 10, 1),
            file("EP10.mkv", false, 10, 1),
            file("EP2.mkv", false, 10, 1),
            file("EP1.mkv", false, 10, 1),
            file("文档", true, 0, 1),
            file("电影", true, 0, 1),
        ];

        sort_entries_in_place(&mut entries, "name", true, Some("zh-CN"));
        let names: Vec<&str> = entries.iter().map(|e| e.name.as_str()).collect();

        // Folders first (dianying < wendang).
        assert_eq!(&names[0..2], &["电影", "文档"]);

        // Natural numeric order for Latin & Chinese episode numbers.
        let ep1 = names.iter().position(|n| *n == "EP1.mkv").unwrap();
        let ep2 = names.iter().position(|n| *n == "EP2.mkv").unwrap();
        let ep10 = names.iter().position(|n| *n == "EP10.mkv").unwrap();
        assert!(
            ep1 < ep2 && ep2 < ep10,
            "expected EP1 < EP2 < EP10: {names:?}"
        );

        let d1 = names.iter().position(|n| *n == "第1集.mp4").unwrap();
        let d2 = names.iter().position(|n| *n == "第2集.mp4").unwrap();
        let d10 = names.iter().position(|n| *n == "第10集.mp4").unwrap();
        assert!(
            d1 < d2 && d2 < d10,
            "expected 第1集 < 第2集 < 第10集: {names:?}"
        );

        // Pinyin order: 阿(a) < 北(bei) < 成(cheng) < 上(shang) < 张(zhang).
        let ali = names.iter().position(|n| *n == "阿狸.txt").unwrap();
        let beijing = names.iter().position(|n| *n == "北京.mkv").unwrap();
        let chengdu = names.iter().position(|n| *n == "成都.mkv").unwrap();
        let shanghai = names.iter().position(|n| *n == "上海.mkv").unwrap();
        let zhangsan = names.iter().position(|n| *n == "张三.txt").unwrap();
        assert!(
            ali < beijing && beijing < chengdu && chengdu < shanghai && shanghai < zhangsan,
            "expected Pinyin order: {names:?}"
        );
    }

    #[test]
    fn folders_stay_on_top_even_when_descending() {
        let mut entries = vec![
            file("a.txt", false, 100, 10),
            file("z.txt", false, 200, 20),
            file("Alpha", true, 0, 1),
            file("Beta", true, 0, 2),
        ];

        sort_entries_in_place(&mut entries, "name", false, Some("en-US"));
        let names: Vec<&str> = entries.iter().map(|e| e.name.as_str()).collect();
        assert_eq!(names, vec!["Beta", "Alpha", "z.txt", "a.txt"]);
    }

    #[test]
    fn other_locales_follow_native_collation_rules() {
        // German: ä sorts alongside a (before b), unlike ASCII/Unicode code point order.
        let mut de_entries = vec![
            file("b.txt", false, 1, 1),
            file("ä.txt", false, 1, 1),
            file("a.txt", false, 1, 1),
        ];
        sort_entries_in_place(&mut de_entries, "name", true, Some("de-DE"));
        let de_names: Vec<&str> = de_entries.iter().map(|e| e.name.as_str()).collect();
        assert_eq!(de_names, vec!["a.txt", "ä.txt", "b.txt"]);

        // Japanese: あ < い < う and numeric ordering.
        let mut ja_entries = vec![
            file("う2.txt", false, 1, 1),
            file("あ10.txt", false, 1, 1),
            file("あ2.txt", false, 1, 1),
            file("い1.txt", false, 1, 1),
        ];
        sort_entries_in_place(&mut ja_entries, "name", true, Some("ja-JP"));
        let ja_names: Vec<&str> = ja_entries.iter().map(|e| e.name.as_str()).collect();
        assert_eq!(ja_names, vec!["あ2.txt", "あ10.txt", "い1.txt", "う2.txt"]);
    }
}
