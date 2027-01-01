-- One row for each different report. `id` is the SHA-256 of the text, so a report sent twice is kept once.
CREATE TABLE reports (
  id TEXT PRIMARY KEY,
  day TEXT NOT NULL,
  what TEXT NOT NULL,
  heron_version TEXT NOT NULL,
  place TEXT,
  text TEXT NOT NULL
);
CREATE INDEX reports_by_day ON reports (day);
