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
use std::sync::OnceLock;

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

static PINYIN_COLLATOR: OnceLock<CollatorBorrowed<'static>> = OnceLock::new();
static EN_COLLATOR: OnceLock<CollatorBorrowed<'static>> = OnceLock::new();

fn build_collator_uncached(normalized: &str) -> CollatorBorrowed<'static> {
    let locale = Locale::try_from_str(normalized)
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

fn default_pinyin_collator() -> &'static CollatorBorrowed<'static> {
    PINYIN_COLLATOR.get_or_init(|| build_collator_uncached("zh-u-co-pinyin"))
}

/// Runs `f` with a cached ICU4X collator for common locales (`zh-u-co-pinyin`, `en`),
/// avoiding per-sort collator allocations on the hot UI path.
fn with_collator<R>(
    locale_tag: Option<&str>,
    f: impl FnOnce(&CollatorBorrowed<'static>) -> R,
) -> R {
    let normalized = normalize_locale_tag(locale_tag);
    if normalized.eq_ignore_ascii_case("zh-u-co-pinyin") {
        return f(default_pinyin_collator());
    }
    if normalized.eq_ignore_ascii_case("en") || normalized.eq_ignore_ascii_case("en-us") {
        let coll = EN_COLLATOR.get_or_init(|| build_collator_uncached("en-US"));
        return f(coll);
    }
    let coll = build_collator_uncached(&normalized);
    f(&coll)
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
    let key = sort_by.trim().to_ascii_lowercase();
    with_collator(locale_tag, |collator| {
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
    });
}

/// Strips leading fansub/release brackets (`[ANi]`, `【字幕组】`, `(2024)`)
/// and leading decorative punctuation (including CJK quotation marks `「」`/`『』`
/// without discarding the quoted title text itself) before computing a title's
/// index bucket.
pub fn strip_leading_decorations(raw: &str) -> &str {
    let mut s = raw.trim();
    loop {
        let mut matched = false;
        for (open, close) in [('[', ']'), ('【', '】'), ('(', ')'), ('（', '）')] {
            if let Some(after_open) = s.strip_prefix(open) {
                if let Some(end_idx) = after_open.find(close) {
                    let rest = after_open[end_idx + close.len_utf8()..].trim_start();
                    if !rest.is_empty() {
                        s = rest;
                        matched = true;
                        break;
                    }
                }
            }
        }
        if !matched {
            break;
        }
    }
    const IGNORED: &[char] = &[
        ' ', '\t', '\r', '\n', '「', '」', '『', '』', '【', '】', '[', ']', '(', ')', '（', '）',
        '《', '》', '〈', '〉', '"', '\'', '·', '•', '-', '+', '_', '~', '!', '@', '#', '$', '%',
        '^', '&', '*', '.', ',', ':', ';', '・', '　',
    ];
    let trimmed = s.trim_start_matches(IGNORED);
    if trimmed.is_empty() {
        s
    } else {
        trimmed
    }
}

/// Maps ASCII and common Latin-1 accented letters to `'A'`..=`'Z'`.
fn latin_initial(c: char) -> Option<&'static str> {
    const LETTERS: [&str; 26] = [
        "A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L", "M", "N", "O", "P", "Q", "R",
        "S", "T", "U", "V", "W", "X", "Y", "Z",
    ];
    if c.is_ascii_alphabetic() {
        let idx = (c.to_ascii_uppercase() as u8 - b'A') as usize;
        return Some(LETTERS[idx]);
    }
    let mapped = match c {
        'À'..='Å' | 'à'..='å' => 'A',
        'Ç' | 'ç' => 'C',
        'È'..='Ë' | 'è'..='ë' => 'E',
        'Ì'..='Ï' | 'ì'..='ï' => 'I',
        'Ñ' | 'ñ' => 'N',
        'Ò'..='Ö' | 'Ø' | 'ò'..='ö' | 'ø' => 'O',
        'Ù'..='Ü' | 'ù'..='ü' => 'U',
        'Ý' | 'ý' | 'ÿ' => 'Y',
        _ => return None,
    };
    Some(LETTERS[(mapped as u8 - b'A') as usize])
}

/// Maps Japanese Hiragana, fullwidth Katakana, and halfwidth Katakana to their
/// Hepburn Romaji initial letter (`'A'`..=`'Z'`).
fn japanese_kana_initial(c: char) -> Option<&'static str> {
    // Normalize Katakana (U+30A1..=U+30F6) to Hiragana (U+3041..=U+3096).
    let h = match c {
        '\u{30A1}'..='\u{30F6}' => char::from_u32(c as u32 - 0x60)?,
        '\u{3041}'..='\u{3096}' => c,
        // Halfwidth Katakana
        'ｱ' | 'ｧ' => 'あ',
        'ｲ' | 'ｨ' => 'い',
        'ｳ' | 'ｩ' => 'う',
        'ｴ' | 'ｪ' => 'え',
        'ｵ' | 'ｫ' => 'お',
        'ｶ'..='ｺ' => 'か',
        'ｻ'..='ｿ' => 'さ',
        'ﾀ'..='ﾄ' | 'ｯ' => 'た',
        'ﾅ'..='ﾉ' => 'な',
        'ﾊ'..='ﾎ' => 'は',
        'ﾏ'..='ﾓ' => 'ま',
        'ﾔ'..='ﾖ' | 'ｬ'..='ｮ' => 'や',
        'ﾗ'..='ﾛ' => 'ら',
        'ﾜ' | 'ｦ' => 'わ',
        'ﾝ' => 'ん',
        _ => return None,
    };
    let bucket = match h {
        'ぁ' | 'あ' => "A",
        'ぃ' | 'い' => "I",
        'ぅ' | 'う' => "U",
        'ぇ' | 'え' => "E",
        'ぉ' | 'お' => "O",
        'か' | 'き' | 'く' | 'け' | 'こ' | 'ゕ' | 'ゖ' => "K",
        'が' | 'ぎ' | 'ぐ' | 'げ' | 'ご' => "G",
        'さ' | 'し' | 'す' | 'せ' | 'そ' => "S",
        'ざ' | 'じ' | 'ず' | 'ぜ' | 'ぞ' => "Z",
        'た' | 'ち' | 'っ' | 'つ' | 'て' | 'と' => "T",
        'だ' | 'ぢ' | 'づ' | 'で' | 'ど' => "D",
        'な' | 'に' | 'ぬ' | 'ね' | 'の' | 'ん' => "N",
        'は' | 'ひ' | 'ふ' | 'へ' | 'ほ' => "H",
        'ば' | 'び' | 'ぶ' | 'べ' | 'ぼ' => "B",
        'ぱ' | 'ぴ' | 'ぷ' | 'ぺ' | 'ぽ' => "P",
        'ま' | 'み' | 'む' | 'め' | 'も' => "M",
        'ゃ' | 'や' | 'ゅ' | 'ゆ' | 'ょ' | 'よ' => "Y",
        'ら' | 'り' | 'る' | 'れ' | 'ろ' => "R",
        'ゎ' | 'わ' | 'ゐ' | 'ゑ' | 'を' => "W",
        'ゔ' => "V",
        _ => return None,
    };
    Some(bucket)
}

/// Standard CLDR `zh-u-co-pinyin` first-character boundaries for the 23 Pinyin
/// initials (`I`, `U`, `V` have no Mandarin Pinyin syllables).
const PINYIN_BOUNDARIES: [(&str, &str); 23] = [
    ("A", "吖"),
    ("B", "八"),
    ("C", "嚓"),
    ("D", "咑"),
    ("E", "妸"),
    ("F", "发"),
    ("G", "旮"),
    ("H", "哈"),
    ("J", "丌"),
    ("K", "咔"),
    ("L", "垃"),
    ("M", "妈"),
    ("N", "拿"),
    ("O", "噢"),
    ("P", "妑"),
    ("Q", "七"),
    ("R", "呥"),
    ("S", "仨"),
    ("T", "他"),
    ("W", "屲"),
    ("X", "夕"),
    ("Y", "丫"),
    ("Z", "帀"),
];

/// Classifies a single CJK ideograph into `'A'`..=`'Z'` using ICU4X `zh-u-co-pinyin`.
fn pinyin_initial_with(collator: &CollatorBorrowed<'static>, c: char) -> &'static str {
    let mut buf = [0u8; 4];
    let s = c.encode_utf8(&mut buf);
    if collator.compare(s, PINYIN_BOUNDARIES[0].1) == Ordering::Less {
        return "#";
    }
    let mut lo = 0usize;
    let mut hi = PINYIN_BOUNDARIES.len();
    while lo + 1 < hi {
        let mid = lo + (hi - lo) / 2;
        if collator.compare(s, PINYIN_BOUNDARIES[mid].1) == Ordering::Less {
            hi = mid;
        } else {
            lo = mid;
        }
    }
    PINYIN_BOUNDARIES[lo].0
}

fn classify_with(collator: &CollatorBorrowed<'static>, raw_name: &str) -> &'static str {
    let cleaned = strip_leading_decorations(raw_name);
    let Some(first) = cleaned.chars().next() else {
        return "#";
    };
    if let Some(letter) = latin_initial(first) {
        return letter;
    }
    if first.is_ascii_digit() {
        return "#";
    }
    if let Some(kana) = japanese_kana_initial(first) {
        return kana;
    }
    let cp = first as u32;
    let is_han = (0x4E00..=0x9FFF).contains(&cp)
        || (0x3400..=0x4DBF).contains(&cp)
        || (0xF900..=0xFAFF).contains(&cp);
    if is_han {
        return pinyin_initial_with(collator, first);
    }
    "#"
}

/// Batch-classifies a slice of entry names into `'A'`..=`'Z'` or `'#'` using the
/// process-wide cached ICU4X `zh-u-co-pinyin` collator instance.
pub fn classify_entry_buckets(names: &[String]) -> Vec<String> {
    let collator = default_pinyin_collator();
    names
        .iter()
        .map(|n| classify_with(collator, n).to_string())
        .collect()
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

    #[test]
    fn classifies_latin_pinyin_kana_and_symbols_accurately() {
        let cases: &[(&str, &str)] = &[
            ("Avatar", "A"),
            ("spider-man", "S"),
            ("Étoile", "E"),
            ("1917.mkv", "#"),
            ("007：无暇赴死", "#"),
            ("[ANi] 葬送的芙莉莲", "Z"),
            ("【字幕组】进击的巨人", "J"),
            ("【星辰之海】", "X"),
            ("「破晓之星」冒险物语", "P"),
            ("『逆流而上』奇幻录", "N"),
            ("阿狸", "A"),
            ("北京", "B"),
            ("成都", "C"),
            ("大话西游", "D"),
            ("恶魔", "E"),
            ("飞驰人生", "F"),
            ("功夫", "G"),
            ("黑神话", "H"),
            ("柯南", "K"),
            ("流浪地球", "L"),
            ("名侦探柯南", "M"),
            ("哪吒", "N"),
            ("偶遇", "O"),
            ("飘", "P"),
            ("千与千寻", "Q"),
            ("热血", "R"),
            ("三体", "S"),
            ("唐人街探案", "T"),
            ("无间道", "W"),
            ("西游记", "X"),
            ("英雄", "Y"),
            ("战狼", "Z"),
            ("あの日見た花の名前", "A"),
            ("すずめの戸締まり", "S"),
            ("ドラえもん", "D"),
            ("ポケットモンスター", "P"),
            ("ガンダム", "G"),
            ("ワンピース", "W"),
            ("ニャンコ先生", "N"),
            ("!!!special", "S"),
            ("!!!???", "#"),
            ("한국어", "#"),
        ];
        let names: Vec<String> = cases.iter().map(|(n, _)| (*n).to_string()).collect();
        let actual = classify_entry_buckets(&names);
        for ((name, expected), got) in cases.iter().zip(actual.iter()) {
            assert_eq!(
                got.as_str(),
                *expected,
                "name `{name}` expected bucket `{expected}`, got `{got}`"
            );
        }
    }
}
