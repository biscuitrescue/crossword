//! Import from Crossword Labs (crosswordlabs.com).
//!
//! A public puzzle page (`/view/<slug>`) embeds the solution grid as a
//! `var grid = [...]` script literal and lists the clues as
//! `<li id="clue-N">`, where `N` is the word index stored in the grid cells.
//! Crossword Labs numbers clues its own way, so the clues are renumbered with
//! this server's numbering ([`Grid::slots`]).

use std::collections::HashMap;

use serde::Deserialize;

use crate::puzzle::{ClueSet, ClueText, Direction, Grid};

pub struct Imported {
    pub title: String,
    pub grid: Vec<String>,
    pub clues: ClueSet,
}

#[derive(Deserialize)]
struct Cell {
    char: String,
    across: Option<WordRef>,
    down: Option<WordRef>,
}

#[derive(Deserialize)]
struct WordRef {
    index: u32,
    is_start_of_word: bool,
}

/// Turns a link to a puzzle into the URL of its public page, or explains why
/// the link is not a Crossword Labs puzzle. Only crosswordlabs.com is fetched.
pub fn page_url(link: &str) -> Result<String, String> {
    let rest = link.trim();
    let rest = rest.strip_prefix("https://").or_else(|| rest.strip_prefix("http://")).unwrap_or(rest);
    let rest = rest.strip_prefix("www.").unwrap_or(rest);
    let bad = || format!("'{link}' is not a Crossword Labs puzzle link (expected https://crosswordlabs.com/view/<name>)");
    let path = rest.strip_prefix("crosswordlabs.com/").ok_or_else(bad)?;
    let path = path.split(['?', '#']).next().unwrap_or_default();
    let mut parts = path.split('/');
    let (kind, slug) = (parts.next().unwrap_or_default(), parts.next().unwrap_or_default());
    let slug_ok = !slug.is_empty() && slug.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_');
    if !matches!(kind, "view" | "embed" | "print") || !slug_ok || parts.any(|p| !p.is_empty()) {
        return Err(bad());
    }
    Ok(format!("https://crosswordlabs.com/view/{slug}"))
}

/// Parses a Crossword Labs puzzle page.
pub fn parse(html: &str) -> Result<Imported, String> {
    let cells = grid_literal(html)?;
    let height = cells.len();
    let width = cells.first().map_or(0, Vec::len);

    let mut rows = Vec::with_capacity(height);
    // word index -> (row, col, direction) of its first letter
    let mut starts: HashMap<u32, (usize, usize, Direction)> = HashMap::new();
    for (r, row) in cells.iter().enumerate() {
        if row.len() != width {
            return Err("the puzzle grid is not rectangular".into());
        }
        let mut text = String::with_capacity(width);
        for (c, cell) in row.iter().enumerate() {
            let Some(cell) = cell else {
                text.push('#');
                continue;
            };
            let mut chars = cell.char.chars();
            match (chars.next(), chars.next()) {
                (Some(ch), None) if ch.is_ascii_alphanumeric() => text.push(ch.to_ascii_uppercase()),
                _ => {
                    return Err(format!(
                        "row {}, column {} holds '{}'; only the letters A-Z and digits are supported",
                        r + 1,
                        c + 1,
                        cell.char
                    ))
                }
            }
            for (word, direction) in [(&cell.across, Direction::Across), (&cell.down, Direction::Down)] {
                if let Some(w) = word.as_ref().filter(|w| w.is_start_of_word) {
                    starts.insert(w.index, (r, c, direction));
                }
            }
        }
        rows.push(text);
    }

    let grid = Grid::parse(&rows).map_err(|e| format!("this puzzle can't be imported: {e}"))?;
    let slots = grid.slots();
    let mut clues = ClueSet::default();
    for (index, text) in clue_items(html) {
        let Some(&(row, col, direction)) = starts.get(&index) else { continue };
        let Some(slot) = slots.iter().find(|s| s.row == row && s.col == col && s.direction == direction) else {
            continue;
        };
        let list = match direction {
            Direction::Across => &mut clues.across,
            Direction::Down => &mut clues.down,
        };
        list.push(ClueText { number: slot.number, clue: text });
    }
    clues.across.sort_by_key(|c| c.number);
    clues.down.sort_by_key(|c| c.number);

    let title = meta_content(html, "og:title")
        .filter(|t| !t.is_empty())
        .unwrap_or_else(|| "Crossword Labs import".into());
    Ok(Imported { title, grid: grid.rows(), clues })
}

fn grid_literal(html: &str) -> Result<Vec<Vec<Option<Cell>>>, String> {
    let missing = || "no puzzle found on the page (is this a Crossword Labs puzzle?)".to_string();
    let start = html.find("var grid = ").ok_or_else(missing)? + "var grid = ".len();
    // The literal is valid JSON; parse only the first value and ignore the rest.
    let mut values = serde_json::Deserializer::from_str(&html[start..]).into_iter::<Vec<Vec<Option<Cell>>>>();
    match values.next() {
        Some(Ok(cells)) if !cells.is_empty() => Ok(cells),
        Some(Err(e)) => Err(format!("could not read the puzzle grid: {e}")),
        _ => Err(missing()),
    }
}

/// `(word index, clue text)` for every `<li ... id="clue-N">` on the page.
fn clue_items(html: &str) -> Vec<(u32, String)> {
    let mut out = Vec::new();
    let mut rest = html;
    while let Some(pos) = rest.find("id=\"clue-") {
        rest = &rest[pos + "id=\"clue-".len()..];
        let digits: String = rest.chars().take_while(char::is_ascii_digit).collect();
        let Ok(index) = digits.parse::<u32>() else { continue };
        let Some(open_end) = rest.find('>') else { break };
        let body = &rest[open_end + 1..];
        let Some(close) = body.find("</li>") else { break };
        let mut inner = &body[..close];
        // Drop the "<strong>3.</strong>" number label.
        if let Some(end) = inner.find("</strong>") {
            inner = &inner[end + "</strong>".len()..];
        }
        out.push((index, unescape(&strip_tags(inner)).trim().to_string()));
    }
    out
}

fn meta_content(html: &str, property: &str) -> Option<String> {
    let tag = format!("property=\"{property}\" content=\"");
    let start = html.find(&tag)? + tag.len();
    let end = html[start..].find('"')?;
    Some(unescape(&html[start..start + end]).trim().to_string())
}

fn strip_tags(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut in_tag = false;
    for ch in s.chars() {
        match ch {
            '<' => in_tag = true,
            '>' => in_tag = false,
            c if !in_tag => out.push(c),
            _ => {}
        }
    }
    out
}

fn unescape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(amp) = rest.find('&') {
        out.push_str(&rest[..amp]);
        rest = &rest[amp..];
        let decoded = rest.find(';').filter(|&semi| semi <= 10).and_then(|semi| {
            let ch = match &rest[1..semi] {
                "amp" => Some('&'),
                "lt" => Some('<'),
                "gt" => Some('>'),
                "quot" => Some('"'),
                "apos" => Some('\''),
                "nbsp" => Some(' '),
                e if e.starts_with("#x") || e.starts_with("#X") => {
                    u32::from_str_radix(&e[2..], 16).ok().and_then(char::from_u32)
                }
                e if e.starts_with('#') => e[1..].parse().ok().and_then(char::from_u32),
                _ => None,
            }?;
            Some((ch, semi))
        });
        match decoded {
            Some((ch, semi)) => {
                out.push(ch);
                rest = &rest[semi + 1..];
            }
            None => {
                out.push('&');
                rest = &rest[1..];
            }
        }
    }
    out.push_str(rest);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    // A trimmed page in Crossword Labs' markup: CAT across, CAR down, sharing the C.
    const PAGE: &str = r#"<html><head><meta property="og:title" content="Pets &amp; Cars" /></head><body>
<ol id="across"><li role="button" tabindex="0" id="clue-0"><strong>1.</strong> Feline friend&#x27;s name</li></ol>
<ol id="down"><li role="button" tabindex="0" id="clue-1"><strong>1.</strong> It has &quot;wheels&quot;</li></ol>
<script>
var grid = [[{"char": "c", "across": {"index": 0, "is_start_of_word": true}, "down": {"index": 1, "is_start_of_word": true}}, {"char": "a", "across": {"index": 0, "is_start_of_word": false}, "down": null}, {"char": "t", "across": {"index": 0, "is_start_of_word": false}, "down": null}], [{"char": "a", "down": {"index": 1, "is_start_of_word": false}, "across": null}, null, null], [{"char": "r", "down": {"index": 1, "is_start_of_word": false}, "across": null}, null, null]];
var index_to_row_column = [];
</script></body></html>"#;

    #[test]
    fn parses_grid_clues_and_title() {
        let p = parse(PAGE).unwrap();
        assert_eq!(p.title, "Pets & Cars");
        assert_eq!(p.grid, vec!["CAT", "A##", "R##"]);
        assert_eq!(p.clues.get(Direction::Across, 1), Some("Feline friend's name"));
        assert_eq!(p.clues.get(Direction::Down, 1), Some("It has \"wheels\""));
        let report = crate::puzzle::validate(&p.grid, &p.clues);
        assert!(report.valid, "{:?}", report.errors);
    }

    #[test]
    fn rejects_pages_without_a_puzzle() {
        assert!(parse("<html>nothing here</html>").is_err());
    }

    #[test]
    fn accepts_only_crosswordlabs_links() {
        let want = Ok("https://crosswordlabs.com/view/the-planets".to_string());
        assert_eq!(page_url("https://crosswordlabs.com/view/the-planets"), want);
        assert_eq!(page_url(" crosswordlabs.com/embed/the-planets?x=1 "), want);
        assert_eq!(page_url("https://www.crosswordlabs.com/view/the-planets/"), want);
        assert!(page_url("https://crosswordlabs.com.evil.example/view/x").is_err());
        assert!(page_url("https://evil.example/crosswordlabs.com/view/x").is_err());
        assert!(page_url("https://crosswordlabs.com/view/../admin").is_err());
        assert!(page_url("https://crosswordlabs.com/edit/x").is_err());
    }
}
