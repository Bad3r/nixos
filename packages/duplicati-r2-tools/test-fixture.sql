-- Synthetic Duplicati schema-v19 subset that exercises every duplicati-r2-list
-- subcommand. Only tables / views the CLI touches are created; everything else
-- (Block, BlocksetEntry, Remotevolume, BlocklistHash, ...) is omitted because
-- Cut A is metadata-only.

CREATE TABLE Version (ID INTEGER PRIMARY KEY, Version INTEGER NOT NULL);
INSERT INTO Version VALUES (1, 19);

CREATE TABLE Configuration (Key TEXT PRIMARY KEY, Value TEXT);
INSERT INTO Configuration VALUES
  ('blocksize', '102400'),
  ('blockhash', 'SHA256');

CREATE TABLE PathPrefix (ID INTEGER PRIMARY KEY, Prefix TEXT NOT NULL UNIQUE);
INSERT INTO PathPrefix VALUES
  (1, '/data/'),
  (2, '/data/sub/'),
  (3, '/data/[1.0.0]/'),
  (4, '/data/1/');

CREATE TABLE FileLookup (
  ID INTEGER PRIMARY KEY,
  PrefixID INTEGER NOT NULL,
  Path TEXT NOT NULL,
  BlocksetID INTEGER,
  MetadataID INTEGER
);
-- BlocksetID -100 is FOLDER_BLOCKSET_ID, -200 is SYMLINK_BLOCKSET_ID per
-- Duplicati's LocalDatabase.cs. Neither value exists in Blockset, so the
-- CLI's stat/history/grep/ls queries must LEFT JOIN to return these rows.
INSERT INTO FileLookup VALUES
  (1, 1, 'one.txt',     101, 201),
  (2, 1, 'two.log',     102, 202),
  (3, 2, 'three.txt',   103, 203),
  (4, 2, '',           -100, 204),  -- /data/sub/ directory entry
  (5, 1, 'link.txt',   -200, 205),  -- symlink at /data/link.txt
  (6, 3, 'literal.txt', 104, 206),
  (7, 4, 'false.txt',   105, 207);

CREATE VIEW File AS
  SELECT FileLookup.ID         AS ID,
         PathPrefix.Prefix || FileLookup.Path AS Path,
         FileLookup.BlocksetID AS BlocksetID,
         FileLookup.MetadataID AS MetadataID
  FROM FileLookup JOIN PathPrefix ON FileLookup.PrefixID = PathPrefix.ID;

CREATE TABLE Blockset (
  ID INTEGER PRIMARY KEY,
  Length INTEGER,
  FullHash TEXT
);
INSERT INTO Blockset VALUES
  (101, 12,        'hash-one'),
  (102, 4096,      'hash-two'),
  (103, 1048576,   'hash-three'),
  (104, 32,        'hash-literal'),
  (105, 32,        'hash-false');

CREATE TABLE Remotevolume (
  ID INTEGER PRIMARY KEY,
  Name TEXT,
  Type TEXT,
  State TEXT
);
INSERT INTO Remotevolume VALUES
  (1, 'duplicati-20260101T000000Z.dlist.zip.aes', 'Files',  'Verified'),
  (2, 'duplicati-20260201T000000Z.dlist.zip.aes', 'Files',  'Verified');

CREATE TABLE Fileset (
  ID INTEGER PRIMARY KEY,
  VolumeID INTEGER,
  Timestamp INTEGER,
  IsFullBackup INTEGER
);
INSERT INTO Fileset VALUES
  (1, 1, 1767225600, 1),  -- 2026-01-01T00:00:00Z
  (2, 2, 1769904000, 0);  -- 2026-02-01T00:00:00Z

CREATE TABLE FilesetEntry (
  FilesetID INTEGER,
  FileID INTEGER,
  Lastmodified INTEGER,
  PRIMARY KEY (FilesetID, FileID)
);
INSERT INTO FilesetEntry VALUES
  (1, 1, 639027968000000000),
  (1, 2, 639027969000000000),
  (1, 3, 639027970000000000),
  (1, 4, 639027971000000000),  -- /data/sub/ directory entry
  (1, 5, 639027972000000000),  -- /data/link.txt symlink
  (1, 6, 639027973000000000),
  (1, 7, 639027974000000000),
  (2, 1, 639054968000000000),  -- one.txt appears in both snapshots
  (2, 2, 639054969000000000),  -- two.log appears in both
  (2, 4, 639054970000000000),  -- /data/sub/ persists in snapshot 2
  (2, 5, 639054971000000000),  -- /data/link.txt persists in snapshot 2
  (2, 6, 639054972000000000),
  (2, 7, 639054973000000000);
-- three.txt only in snapshot 1; absent from snapshot 2 (deletion).
