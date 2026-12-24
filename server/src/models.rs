use std::{fmt, str::FromStr};

use chrono::NaiveDate;
use serde::{Deserialize, Serialize};
use utoipa::ToSchema;

use crate::puzzle::{cell_hash, ClueSet, Direction, Grid, BLOCK};

macro_rules! string_enum {
    ($name:ident { $($variant:ident => $text:literal),+ $(,)? }) => {
        #[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize, ToSchema)]
        #[serde(rename_all = "lowercase")]
        pub enum $name { $($variant),+ }

        impl $name {
            pub const ALL: &'static [$name] = &[$($name::$variant),+];
            pub fn as_str(self) -> &'static str {
                match self { $($name::$variant => $text),+ }
            }
        }

        impl FromStr for $name {
            type Err = String;
            fn from_str(s: &str) -> Result<Self, Self::Err> {
                match s.to_ascii_lowercase().as_str() {
                    $($text => Ok($name::$variant),)+
                    other => Err(format!("unknown {} '{}'", stringify!($name).to_lowercase(), other)),
                }
            }
        }

        impl fmt::Display for $name {
            fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str(self.as_str())
            }
        }
    };
}

string_enum!(Difficulty { Easy => "easy", Medium => "medium", Hard => "hard", Expert => "expert" });
string_enum!(Status { Draft => "draft", Scheduled => "scheduled", Published => "published" });
string_enum!(Role { Player => "player", Admin => "admin" });

// ---------- users ----------

#[derive(Clone, Debug, sqlx::FromRow)]
pub struct UserRow {
    pub id: String,
    pub email: String,
    pub display_name: String,
    pub password_hash: String,
    pub role: String,
    pub created_at: String,
    pub email_verified_at: Option<String>,
}

#[derive(Clone, Debug, Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct UserOut {
    pub id: String,
    pub email: String,
    pub display_name: String,
    pub role: Role,
    pub email_verified: bool,
}

impl From<&UserRow> for UserOut {
    fn from(u: &UserRow) -> Self {
        UserOut {
            id: u.id.clone(),
            email: u.email.clone(),
            display_name: u.display_name.clone(),
            role: u.role.parse().unwrap_or(Role::Player),
            email_verified: u.email_verified_at.is_some(),
        }
    }
}

// ---------- categories ----------

#[derive(Clone, Debug, Serialize, ToSchema, sqlx::FromRow)]
#[serde(rename_all = "camelCase")]
pub struct Category {
    pub slug: String,
    pub name: String,
    pub description: String,
    pub default_size: Option<i64>,
    pub sort_order: i64,
    /// Number of puzzles currently live in this category.
    #[sqlx(default)]
    pub puzzle_count: i64,
}

// ---------- puzzles ----------

#[derive(Clone, Debug, sqlx::FromRow)]
pub struct PuzzleRow {
    pub id: String,
    pub title: String,
    pub author: String,
    pub category: String,
    pub difficulty: String,
    pub width: i64,
    pub height: i64,
    pub grid: String,
    pub clues: String,
    pub salt: String,
    pub publish_date: Option<String>,
    pub status: String,
    pub created_by: Option<String>,
    pub created_at: String,
    pub updated_at: String,
}

impl PuzzleRow {
    pub fn grid(&self) -> anyhow::Result<Grid> {
        let rows: Vec<String> = serde_json::from_str(&self.grid)?;
        Grid::parse(&rows).map_err(anyhow::Error::msg)
    }

    pub fn clue_set(&self) -> anyhow::Result<ClueSet> {
        Ok(serde_json::from_str(&self.clues)?)
    }

    pub fn summary(&self) -> PuzzleSummary {
        PuzzleSummary {
            id: self.id.clone(),
            title: self.title.clone(),
            author: self.author.clone(),
            category: self.category.clone(),
            difficulty: self.difficulty.parse().unwrap_or(Difficulty::Easy),
            width: self.width,
            height: self.height,
            publish_date: self.publish_date.clone(),
        }
    }

    /// Player-facing view: block layout, clue positions and salted per-cell
    /// hashes. Answer letters are never included.
    pub fn to_public(&self) -> anyhow::Result<PublicPuzzle> {
        let grid = self.grid()?;
        let clues = self.clue_set()?;
        let layout = grid
            .cells
            .chunks(grid.width)
            .map(|row| row.iter().map(|&c| if c == BLOCK { '#' } else { '.' }).collect())
            .collect();
        let cell_hashes = grid
            .cells
            .iter()
            .enumerate()
            .map(|(i, &c)| (c != BLOCK).then(|| cell_hash(&self.salt, i, c)))
            .collect();
        let mut across = Vec::new();
        let mut down = Vec::new();
        for slot in grid.slots() {
            let clue = PublicClue {
                number: slot.number,
                text: clues.get(slot.direction, slot.number).unwrap_or("").to_string(),
                row: slot.row,
                col: slot.col,
                length: slot.cells.len(),
                cells: slot.cells.clone(),
            };
            match slot.direction {
                Direction::Across => across.push(clue),
                Direction::Down => down.push(clue),
            }
        }
        Ok(PublicPuzzle {
            summary: self.summary(),
            layout,
            salt: self.salt.clone(),
            cell_hashes,
            clues: PublicClues { across, down },
        })
    }

    pub fn to_admin(&self, play_count: i64) -> anyhow::Result<AdminPuzzle> {
        Ok(AdminPuzzle {
            summary: self.summary(),
            grid: serde_json::from_str(&self.grid)?,
            clues: self.clue_set()?,
            status: self.status.parse().unwrap_or(Status::Draft),
            created_at: self.created_at.clone(),
            updated_at: self.updated_at.clone(),
            play_count,
        })
    }
}

#[derive(Clone, Debug, Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct PuzzleSummary {
    pub id: String,
    pub title: String,
    pub author: String,
    pub category: String,
    pub difficulty: Difficulty,
    pub width: i64,
    pub height: i64,
    /// YYYY-MM-DD
    pub publish_date: Option<String>,
}

#[derive(Clone, Debug, Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct PublicClue {
    pub number: u32,
    pub text: String,
    pub row: usize,
    pub col: usize,
    pub length: usize,
    /// Row-major cell indices.
    pub cells: Vec<usize>,
}

#[derive(Clone, Debug, Serialize, ToSchema)]
pub struct PublicClues {
    pub across: Vec<PublicClue>,
    pub down: Vec<PublicClue>,
}

#[derive(Clone, Debug, Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct PublicPuzzle {
    #[serde(flatten)]
    pub summary: PuzzleSummary,
    /// One string per row: '#' block, '.' open cell.
    pub layout: Vec<String>,
    pub salt: String,
    /// Row-major; null for blocks. See `cell_hash` in the schema docs.
    pub cell_hashes: Vec<Option<String>>,
    pub clues: PublicClues,
}

#[derive(Clone, Debug, Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct AdminPuzzle {
    #[serde(flatten)]
    pub summary: PuzzleSummary,
    /// Rows with answer letters, '#' blocks and '.' unfilled cells.
    pub grid: Vec<String>,
    pub clues: ClueSet,
    pub status: Status,
    pub created_at: String,
    pub updated_at: String,
    pub play_count: i64,
}

/// Body for creating, updating and importing puzzles. Matches
/// `schema/puzzle.schema.json`.
#[derive(Clone, Debug, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct PuzzleInput {
    /// Ignored on create; used by import to keep stable ids.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
    pub title: String,
    #[serde(default)]
    pub author: String,
    pub category: String,
    pub difficulty: Difficulty,
    pub grid: Vec<String>,
    #[serde(default)]
    pub clues: ClueSet,
    #[serde(default)]
    #[schema(value_type = Option<String>, format = Date)]
    pub publish_date: Option<NaiveDate>,
    #[serde(default = "default_status")]
    pub status: Status,
}

fn default_status() -> Status {
    Status::Draft
}

// ---------- progress ----------

#[derive(Clone, Debug, sqlx::FromRow)]
pub struct ProgressRow {
    pub user_id: String,
    pub puzzle_id: String,
    pub state: String,
    pub time_seconds: i64,
    pub hints_used: i64,
    pub completed: bool,
    pub completed_at: Option<String>,
    pub updated_at: String,
}

#[derive(Clone, Debug, Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct ProgressOut {
    pub puzzle_id: String,
    #[schema(value_type = Object)]
    pub state: serde_json::Value,
    pub time_seconds: i64,
    pub hints_used: i64,
    pub completed: bool,
    pub completed_at: Option<String>,
    pub updated_at: String,
}

impl TryFrom<ProgressRow> for ProgressOut {
    type Error = serde_json::Error;
    fn try_from(p: ProgressRow) -> Result<Self, Self::Error> {
        Ok(ProgressOut {
            puzzle_id: p.puzzle_id,
            state: serde_json::from_str(&p.state)?,
            time_seconds: p.time_seconds,
            hints_used: p.hints_used,
            completed: p.completed,
            completed_at: p.completed_at,
            updated_at: p.updated_at,
        })
    }
}

#[derive(Clone, Debug, Default, Serialize, ToSchema, sqlx::FromRow)]
#[serde(rename_all = "camelCase")]
pub struct Streak {
    pub current_streak: i64,
    pub longest_streak: i64,
    pub last_solved_date: Option<String>,
}
