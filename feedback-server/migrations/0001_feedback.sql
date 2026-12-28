-- One row per answer someone chose to send. `id` is a hash of the content, so sending the same thing twice keeps one.
-- No sender, address or time of day: only the day it came in.
CREATE TABLE feedback (
  id       TEXT PRIMARY KEY,
  day      TEXT NOT NULL,
  rating   TEXT NOT NULL CHECK (rating IN ('up', 'down')),
  reason   TEXT,
  note     TEXT,
  selected TEXT,
  question TEXT,
  answer   TEXT,
  sources  TEXT NOT NULL,
  model    TEXT NOT NULL,
  version  TEXT NOT NULL,
  bytes    INTEGER NOT NULL
);
CREATE INDEX feedback_day ON feedback (day);

-- What came in per day, so a flood is turned away without counting rows.
CREATE TABLE usage (
  day   TEXT PRIMARY KEY,
  count INTEGER NOT NULL DEFAULT 0,
  bytes INTEGER NOT NULL DEFAULT 0
);
CREATE TRIGGER feedback_counted AFTER INSERT ON feedback BEGIN
  INSERT INTO usage (day, count, bytes) VALUES (NEW.day, 1, NEW.bytes)
    ON CONFLICT (day) DO UPDATE SET count = count + 1, bytes = bytes + NEW.bytes;
END;
