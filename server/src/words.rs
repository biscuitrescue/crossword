//! Word list for admin fill suggestions. Loads `WORDLIST_PATH` if set
//! (one word per line, optional `;score` suffix as in common crossword lists),
//! otherwise the small bundled list.

use std::collections::HashMap;

use anyhow::Context;

const BUNDLED: &str = include_str!("../data/words.txt");

pub struct WordList {
    by_length: HashMap<usize, Vec<String>>,
}

impl WordList {
    pub fn load(path: Option<&str>) -> anyhow::Result<Self> {
        let text = match path {
            Some(p) => std::fs::read_to_string(p).with_context(|| format!("reading word list {p}"))?,
            None => BUNDLED.to_string(),
        };
        Ok(Self::from_text(&text))
    }

    pub fn from_text(text: &str) -> Self {
        let mut by_length: HashMap<usize, Vec<String>> = HashMap::new();
        for line in text.lines() {
            let word: String = line
                .split(';')
                .next()
                .unwrap_or("")
                .chars()
                .filter(|c| c.is_ascii_alphanumeric())
                .map(|c| c.to_ascii_uppercase())
                .collect();
            if word.len() >= 2 {
                by_length.entry(word.len()).or_default().push(word);
            }
        }
        for list in by_length.values_mut() {
            list.sort();
            list.dedup();
        }
        WordList { by_length }
    }

    pub fn len(&self) -> usize {
        self.by_length.values().map(Vec::len).sum()
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Words matching a pattern where '.', '?' or ' ' is a wildcard.
    pub fn matches(&self, pattern: &str, limit: usize) -> Vec<String> {
        let pattern: Vec<char> = pattern.chars().map(|c| c.to_ascii_uppercase()).collect();
        let Some(list) = self.by_length.get(&pattern.len()) else {
            return Vec::new();
        };
        list.iter()
            .filter(|w| {
                w.chars()
                    .zip(&pattern)
                    .all(|(c, &p)| matches!(p, '.' | '?' | ' ') || c == p)
            })
            .take(limit)
            .cloned()
            .collect()
    }

    pub fn contains(&self, word: &str) -> bool {
        let word = word.to_ascii_uppercase();
        self.by_length
            .get(&word.len())
            .is_some_and(|list| list.binary_search(&word).is_ok())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn matches_wildcards() {
        let list = WordList::from_text("cat;50\ncot\ndog\ncart\n");
        assert_eq!(list.matches("C.T", 10), vec!["CAT", "COT"]);
        assert_eq!(list.matches("??G", 10), vec!["DOG"]);
        assert!(list.contains("cart"));
        assert!(!list.contains("cars"));
    }
}
