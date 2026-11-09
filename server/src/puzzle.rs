//! Grid model shared by the public API, the admin editor and the seed script:
//! parsing, numbering, validation and the per-cell answer hashes.

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use utoipa::ToSchema;

pub const BLOCK: char = '#';
pub const EMPTY: char = '.';
pub const MIN_SIZE: usize = 3;
pub const MAX_SIZE: usize = 25;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "lowercase")]
pub enum Direction {
    Across,
    Down,
}

#[derive(Clone, Debug, Serialize, Deserialize, ToSchema)]
pub struct ClueText {
    pub number: u32,
    pub clue: String,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize, ToSchema)]
pub struct ClueSet {
    #[serde(default)]
    pub across: Vec<ClueText>,
    #[serde(default)]
    pub down: Vec<ClueText>,
}

impl ClueSet {
    pub fn get(&self, direction: Direction, number: u32) -> Option<&str> {
        let list = match direction {
            Direction::Across => &self.across,
            Direction::Down => &self.down,
        };
        list.iter()
            .find(|c| c.number == number)
            .map(|c| c.clue.as_str())
    }
}

/// A numbered entry in the grid.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Slot {
    pub number: u32,
    pub direction: Direction,
    pub row: usize,
    pub col: usize,
    /// Row-major cell indices covered by the entry.
    pub cells: Vec<usize>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Grid {
    pub width: usize,
    pub height: usize,
    /// Row-major: '#' block, 'A'-'Z'/'0'-'9' letter, '.' unfilled.
    pub cells: Vec<char>,
}

impl Grid {
    /// Parses rows of text. Lowercase letters are upper-cased and spaces or
    /// '?' are treated as unfilled cells.
    pub fn parse(rows: &[String]) -> Result<Grid, String> {
        let height = rows.len();
        if !(MIN_SIZE..=MAX_SIZE).contains(&height) {
            return Err(format!("grid must have {MIN_SIZE}-{MAX_SIZE} rows, got {height}"));
        }
        let width = rows[0].chars().count();
        if !(MIN_SIZE..=MAX_SIZE).contains(&width) {
            return Err(format!("grid must have {MIN_SIZE}-{MAX_SIZE} columns, got {width}"));
        }
        let mut cells = Vec::with_capacity(width * height);
        for (r, row) in rows.iter().enumerate() {
            if row.chars().count() != width {
                return Err(format!("row {} has {} cells, expected {width}", r + 1, row.chars().count()));
            }
            for (c, ch) in row.chars().enumerate() {
                let normalized = match ch {
                    BLOCK => BLOCK,
                    EMPTY | ' ' | '?' => EMPTY,
                    ch if ch.is_ascii_alphanumeric() => ch.to_ascii_uppercase(),
                    other => {
                        return Err(format!("invalid character '{other}' at row {}, column {}", r + 1, c + 1))
                    }
                };
                cells.push(normalized);
            }
        }
        Ok(Grid { width, height, cells })
    }

    pub fn rows(&self) -> Vec<String> {
        self.cells
            .chunks(self.width)
            .map(|row| row.iter().collect())
            .collect()
    }

    pub fn is_block(&self, row: usize, col: usize) -> bool {
        self.cells[row * self.width + col] == BLOCK
    }

    fn open(&self, row: isize, col: isize) -> bool {
        row >= 0
            && col >= 0
            && (row as usize) < self.height
            && (col as usize) < self.width
            && !self.is_block(row as usize, col as usize)
    }

    /// Numbers entries in reading order. An entry is any run of two or more
    /// open cells; a cell is numbered if it starts an across or down entry.
    pub fn slots(&self) -> Vec<Slot> {
        let mut slots = Vec::new();
        let mut number = 0;
        for r in 0..self.height {
            for c in 0..self.width {
                if self.is_block(r, c) {
                    continue;
                }
                let (ri, ci) = (r as isize, c as isize);
                let starts_across = !self.open(ri, ci - 1) && self.open(ri, ci + 1);
                let starts_down = !self.open(ri - 1, ci) && self.open(ri + 1, ci);
                if !starts_across && !starts_down {
                    continue;
                }
                number += 1;
                if starts_across {
                    let cells = (c..self.width)
                        .take_while(|&cc| !self.is_block(r, cc))
                        .map(|cc| r * self.width + cc)
                        .collect();
                    slots.push(Slot { number, direction: Direction::Across, row: r, col: c, cells });
                }
                if starts_down {
                    let cells = (r..self.height)
                        .take_while(|&rr| !self.is_block(rr, c))
                        .map(|rr| rr * self.width + c)
                        .collect();
                    slots.push(Slot { number, direction: Direction::Down, row: r, col: c, cells });
                }
            }
        }
        slots
    }

    /// The letters (or '.') of a slot.
    pub fn pattern(&self, slot: &Slot) -> String {
        slot.cells.iter().map(|&i| self.cells[i]).collect()
    }

    pub fn is_complete(&self) -> bool {
        !self.cells.contains(&EMPTY)
    }

    /// Whether the block pattern has 180-degree rotational symmetry.
    pub fn is_symmetric(&self) -> bool {
        let n = self.cells.len();
        (0..n).all(|i| (self.cells[i] == BLOCK) == (self.cells[n - 1 - i] == BLOCK))
    }

    /// Open cells that cannot be reached from the first open cell.
    fn disconnected_cells(&self) -> Vec<usize> {
        let Some(start) = self.cells.iter().position(|&c| c != BLOCK) else {
            return Vec::new();
        };
        let mut seen = vec![false; self.cells.len()];
        let mut stack = vec![start];
        seen[start] = true;
        while let Some(i) = stack.pop() {
            let (r, c) = ((i / self.width) as isize, (i % self.width) as isize);
            for (dr, dc) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                if self.open(r + dr, c + dc) {
                    let j = (r + dr) as usize * self.width + (c + dc) as usize;
                    if !seen[j] {
                        seen[j] = true;
                        stack.push(j);
                    }
                }
            }
        }
        (0..self.cells.len())
            .filter(|&i| self.cells[i] != BLOCK && !seen[i])
            .collect()
    }
}

#[derive(Clone, Debug, Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct Issue {
    /// e.g. `unfilled_cells`, `missing_clue`, `short_entry`.
    pub code: String,
    pub message: String,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub cells: Vec<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub number: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub direction: Option<Direction>,
}

impl Issue {
    fn new(code: &str, message: impl Into<String>) -> Self {
        Issue { code: code.into(), message: message.into(), cells: Vec::new(), number: None, direction: None }
    }
    fn at_slot(mut self, slot: &Slot) -> Self {
        self.number = Some(slot.number);
        self.direction = Some(slot.direction);
        self.cells = slot.cells.clone();
        self
    }
}

#[derive(Clone, Debug, Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct SlotInfo {
    pub number: u32,
    pub direction: Direction,
    pub row: usize,
    pub col: usize,
    pub length: usize,
    /// Current fill, '.' for unfilled cells.
    pub pattern: String,
    pub clue: Option<String>,
}

#[derive(Clone, Debug, Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct ValidationReport {
    /// True when there are no errors (warnings are allowed).
    pub valid: bool,
    pub errors: Vec<Issue>,
    pub warnings: Vec<Issue>,
    pub slots: Vec<SlotInfo>,
}

/// Validates a grid and its clues. Errors block scheduling/publishing;
/// warnings are advisory (NYT house style).
pub fn validate(rows: &[String], clues: &ClueSet) -> ValidationReport {
    let grid = match Grid::parse(rows) {
        Ok(g) => g,
        Err(msg) => {
            return ValidationReport {
                valid: false,
                errors: vec![Issue::new("grid_shape", msg)],
                warnings: Vec::new(),
                slots: Vec::new(),
            }
        }
    };
    let mut errors = Vec::new();
    let mut warnings = Vec::new();
    let slots = grid.slots();

    if slots.is_empty() {
        errors.push(Issue::new("no_entries", "grid has no entries of two or more letters"));
    }

    let unfilled: Vec<usize> = (0..grid.cells.len()).filter(|&i| grid.cells[i] == EMPTY).collect();
    if !unfilled.is_empty() {
        let mut issue = Issue::new("unfilled_cells", format!("{} cell(s) have no answer letter", unfilled.len()));
        issue.cells = unfilled;
        errors.push(issue);
    }

    let mut seen_answers: Vec<(String, &Slot)> = Vec::new();
    for slot in &slots {
        let label = format!("{}-{}", slot.number, dir_name(slot.direction));
        match clues.get(slot.direction, slot.number) {
            None => errors.push(Issue::new("missing_clue", format!("{label} has no clue")).at_slot(slot)),
            Some(text) if text.trim().is_empty() => {
                errors.push(Issue::new("missing_clue", format!("{label} has an empty clue")).at_slot(slot))
            }
            Some(_) => {}
        }
        if slot.cells.len() == 2 {
            warnings.push(
                Issue::new("short_entry", format!("{label} is only two letters (house minimum is three)"))
                    .at_slot(slot),
            );
        }
        let pattern = grid.pattern(slot);
        if !pattern.contains(EMPTY) {
            if let Some((_, other)) = seen_answers.iter().find(|(p, _)| *p == pattern) {
                warnings.push(
                    Issue::new(
                        "duplicate_entry",
                        format!("{pattern} appears at {label} and {}-{}", other.number, dir_name(other.direction)),
                    )
                    .at_slot(slot),
                );
            }
            seen_answers.push((pattern, slot));
        }
    }

    for (direction, list) in [(Direction::Across, &clues.across), (Direction::Down, &clues.down)] {
        for clue in list {
            if !slots.iter().any(|s| s.direction == direction && s.number == clue.number) {
                warnings.push(Issue {
                    number: Some(clue.number),
                    direction: Some(direction),
                    ..Issue::new(
                        "orphan_clue",
                        format!("clue {}-{} has no matching entry", clue.number, dir_name(direction)),
                    )
                });
            }
        }
    }

    // Cells that belong to fewer than two entries are "unchecked".
    let mut coverage = vec![0u8; grid.cells.len()];
    for slot in &slots {
        for &i in &slot.cells {
            coverage[i] += 1;
        }
    }
    let unchecked: Vec<usize> = (0..grid.cells.len())
        .filter(|&i| grid.cells[i] != BLOCK && coverage[i] < 2)
        .collect();
    if !unchecked.is_empty() {
        let mut issue = Issue::new("unchecked_cells", format!("{} cell(s) are not crossed by two entries", unchecked.len()));
        issue.cells = unchecked;
        warnings.push(issue);
    }

    if !grid.is_symmetric() {
        warnings.push(Issue::new("asymmetric", "block pattern is not rotationally symmetric"));
    }
    let island = grid.disconnected_cells();
    if !island.is_empty() {
        let mut issue = Issue::new("disconnected", "some open cells are cut off from the rest of the grid");
        issue.cells = island;
        warnings.push(issue);
    }

    let slots = slots
        .iter()
        .map(|s| SlotInfo {
            number: s.number,
            direction: s.direction,
            row: s.row,
            col: s.col,
            length: s.cells.len(),
            pattern: grid.pattern(s),
            clue: clues.get(s.direction, s.number).map(str::to_string),
        })
        .collect();

    ValidationReport { valid: errors.is_empty(), errors, warnings, slots }
}

fn dir_name(direction: Direction) -> &'static str {
    match direction {
        Direction::Across => "Across",
        Direction::Down => "Down",
    }
}

/// Hash of one answer cell, sent to players instead of the letter:
/// first 16 hex chars of SHA-256("{salt}:{index}:{LETTER}").
/// The client hashes its own entry the same way to check offline.
pub fn cell_hash(salt: &str, index: usize, letter: char) -> String {
    let mut hasher = Sha256::new();
    hasher.update(format!("{salt}:{index}:{}", letter.to_ascii_uppercase()));
    hex::encode(hasher.finalize())[..16].to_string()
}

pub fn new_salt() -> String {
    use rand::RngCore;
    let mut bytes = [0u8; 16];
    rand::thread_rng().fill_bytes(&mut bytes);
    hex::encode(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rows(v: &[&str]) -> Vec<String> {
        v.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn numbers_in_reading_order() {
        assert!(Grid::parse(&rows(&["#CAT", "DOGS"])).is_err());

        let g = Grid::parse(&rows(&["#CAT", "DOGS", "ARE#", "BEE#"])).unwrap();
        let slots = g.slots();
        let labels: Vec<_> = slots.iter().map(|s| (s.number, s.direction, g.pattern(s))).collect();
        assert_eq!(
            labels,
            vec![
                (1, Direction::Across, "CAT".into()),
                (1, Direction::Down, "CORE".into()),
                (2, Direction::Down, "AGEE".into()),
                (3, Direction::Down, "TS".into()),
                (4, Direction::Across, "DOGS".into()),
                (4, Direction::Down, "DAB".into()),
                (5, Direction::Across, "ARE".into()),
                (6, Direction::Across, "BEE".into()),
            ]
        );
    }

    #[test]
    fn validation_reports_unfilled_and_missing_clues() {
        let clues = ClueSet {
            across: vec![ClueText { number: 1, clue: "Pet".into() }],
            down: vec![],
        };
        let report = validate(&rows(&["CAT", "A.E", "BEE"]), &clues);
        assert!(!report.valid);
        assert!(report.errors.iter().any(|e| e.code == "unfilled_cells" && e.cells == vec![4]));
        assert!(report.errors.iter().any(|e| e.code == "missing_clue" && e.number == Some(1) && e.direction == Some(Direction::Down)));
    }

    #[test]
    fn hash_is_case_insensitive_and_salted() {
        assert_eq!(cell_hash("s", 3, 'a'), cell_hash("s", 3, 'A'));
        assert_ne!(cell_hash("s", 3, 'A'), cell_hash("t", 3, 'A'));
        assert_ne!(cell_hash("s", 3, 'A'), cell_hash("s", 4, 'A'));
        assert_eq!(cell_hash("s", 3, 'A').len(), 16);
    }
}
