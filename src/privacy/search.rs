//! Phase 3: In-memory SQLite FTS5 search index rebuilt from fieldcrypt-sealed rows.
//!
//! Keeps sensitive memory and knowledge rows encrypted at rest on disk with fieldcrypt
//! while preserving full FTS5 BM25 ranking, phrase/boolean/prefix queries, and snippets
//! in a transient :memory: SQLite connection that never writes plaintext to disk.

use crate::store::Store;
use anyhow::{anyhow, bail, Result};
use rusqlite::{params, Connection};
use std::sync::Mutex;

#[derive(Debug, Clone, PartialEq)]
pub struct SearchHit {
    pub doc_id: i64,
    pub snippet: String,
    pub rank: f64,
}

/// Ephemeral in-memory FTS5 index backed by SQLite :memory:.
/// Zero plaintext ever hits disk.
pub struct SealedFtsIndex {
    conn: Mutex<Connection>,
}

impl SealedFtsIndex {
    pub fn new() -> Result<Self> {
        let conn = Connection::open_in_memory()?;
        conn.execute_batch(
            "CREATE VIRTUAL TABLE docs_fts USING fts5(
                title,
                body,
                tags,
                tokenize='porter unicode61'
            );",
        )?;
        Ok(Self {
            conn: Mutex::new(conn),
        })
    }

    /// Insert or replace a decrypted document in the in-memory FTS5 index.
    pub fn upsert(&self, doc_id: i64, title: &str, body: &str, tags: &str) -> Result<()> {
        let db = self.conn.lock().unwrap_or_else(|e| e.into_inner());
        db.execute("DELETE FROM docs_fts WHERE rowid = ?1", params![doc_id])?;
        db.execute(
            "INSERT INTO docs_fts(rowid, title, body, tags) VALUES (?1, ?2, ?3, ?4)",
            params![doc_id, title, body, tags],
        )?;
        Ok(())
    }

    /// Remove a document from the in-memory FTS5 index.
    pub fn delete(&self, doc_id: i64) -> Result<()> {
        let db = self.conn.lock().unwrap_or_else(|e| e.into_inner());
        db.execute("DELETE FROM docs_fts WHERE rowid = ?1", params![doc_id])?;
        Ok(())
    }

    /// Number of indexed documents currently in memory.
    pub fn len(&self) -> Result<usize> {
        let db = self.conn.lock().unwrap_or_else(|e| e.into_inner());
        let count: i64 = db.query_row("SELECT COUNT(*) FROM docs_fts", [], |r| r.get(0))?;
        Ok(count.max(0) as usize)
    }

    pub fn is_empty(&self) -> Result<bool> {
        Ok(self.len()? == 0)
    }

    /// Rebuild an in-memory FTS5 index from fieldcrypt-sealed (doc_id, title, body, tags) tuples.
    /// Fails closed if any sealed field cannot be decrypted with key_hex.
    pub fn rebuild_from_sealed_rows(
        rows: &[(i64, String, String, String)],
        key_hex: &str,
    ) -> Result<Self> {
        let index = Self::new()?;
        let sealer = crate::fieldcrypt::Sealer::new(key_hex)
            .map_err(|_| anyhow!("invalid fieldcrypt key for in-memory FTS5 rebuild"))?;
        let mut db = index.conn.lock().unwrap_or_else(|e| e.into_inner());
        let tx = db.transaction()?;
        {
            let mut stmt = tx.prepare(
                "INSERT INTO docs_fts(rowid, title, body, tags) VALUES (?1, ?2, ?3, ?4)",
            )?;
            for (doc_id, title, body, tags) in rows {
                let open_title = sealer
                    .try_open(title)
                    .map_err(|_| anyhow!("failed to decrypt title for doc {doc_id}"))?;
                let open_body = sealer
                    .try_open(body)
                    .map_err(|_| anyhow!("failed to decrypt body for doc {doc_id}"))?;
                let open_tags = sealer
                    .try_open(tags)
                    .map_err(|_| anyhow!("failed to decrypt tags for doc {doc_id}"))?;
                stmt.execute(params![doc_id, open_title, open_body, open_tags])?;
            }
        }
        tx.commit()?;
        drop(db);
        Ok(index)
    }

    /// Rebuild an in-memory FTS5 index from Heron Store's memories table, opening any
    /// fieldcrypt-sealed rows transparently via Store::open_text.
    pub fn rebuild_from_store_memories(store: &Store) -> Result<Self> {
        let index = Self::new()?;
        let rows: Vec<(i64, String, String)> = {
            let db = store.read();
            let mut st = db.prepare(
                "SELECT id, content, tags FROM memories WHERE invalid_at IS NULL",
            )?;
            let mapped = st.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
            mapped.collect::<rusqlite::Result<_>>()?
        };
        let mut mem_db = index.conn.lock().unwrap_or_else(|e| e.into_inner());
        let tx = mem_db.transaction()?;
        {
            let mut stmt = tx.prepare(
                "INSERT INTO docs_fts(rowid, title, body, tags) VALUES (?1, '', ?2, ?3)",
            )?;
            for (id, content, tags) in rows {
                let body = store.try_open_text(&content)?;
                let tags = store.try_open_text(&tags)?;
                stmt.execute(params![id, body, tags])?;
            }
        }
        tx.commit()?;
        drop(mem_db);
        Ok(index)
    }

    /// Run a BM25-ranked FTS5 query (supports prefix*, "phrases", AND/OR/NOT).
    pub fn search(&self, query: &str, limit: usize) -> Result<Vec<SearchHit>> {
        let q = query.trim();
        if q.is_empty() || limit == 0 {
            return Ok(Vec::new());
        }
        let db = self.conn.lock().unwrap_or_else(|e| e.into_inner());
        let mut st = db.prepare(
            "SELECT rowid, snippet(docs_fts, 1, '', '', '…', 20), bm25(docs_fts)
             FROM docs_fts
             WHERE docs_fts MATCH ?1
             ORDER BY bm25(docs_fts)
             LIMIT ?2",
        )?;
        let hits = st
            .query_map(params![q, limit as i64], |r| {
                Ok(SearchHit {
                    doc_id: r.get(0)?,
                    snippet: r.get(1)?,
                    rank: r.get(2)?,
                })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(hits)
    }

    /// Assert that a raw SQLite row stored on disk is fieldcrypt-sealed before indexing.
    pub fn verify_row_sealed(raw: &str) -> Result<()> {
        if !crate::fieldcrypt::is_sealed(raw) {
            bail!("expected fieldcrypt-sealed row at rest");
        }
        Ok(())
    }
}
