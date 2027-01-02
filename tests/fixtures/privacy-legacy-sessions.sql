-- Legacy rows from before session text and run traces were encrypted.
INSERT INTO sessions(id, title, summary, created_at, updated_at) VALUES
 ('legacy', 'Ferry plans for Lucía', 'Take the morning ferry to the island', 100, 200),
 ('empty', '', NULL, 100, 100),
 ('blank', 'Blank summary', '', 100, 100);
INSERT INTO messages(session_id, json, created_at) VALUES ('legacy', '{"role":"user","content":"When is the ferry?"}', 100);
INSERT INTO kv(k, v) VALUES
 ('fixture:unrelated', 'leave this value unchanged');
