/// The postings refer to *names*, never to files. Only items own a location,
/// timestamps and a kind. Joining the dictionary back must preserve every item.
enum CompactIndex {
    static let timeIndexes = """
        CREATE INDEX IF NOT EXISTS item_mod ON items(modified DESC);
        CREATE INDEX IF NOT EXISTS item_created ON items(created DESC);
        """
    static let dropTimeIndexes = """
        DROP INDEX IF EXISTS item_mod;
        DROP INDEX IF EXISTS item_created;
        """

    static let tables = """
        CREATE TABLE dirs(
          id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, parent_id INTEGER REFERENCES dirs(id),
          device INTEGER NOT NULL DEFAULT 0, inode TEXT NOT NULL DEFAULT '0', direct_n INTEGER NOT NULL DEFAULT 0);
        CREATE INDEX dirs_parent ON dirs(parent_id);
        CREATE TABLE kinds(id INTEGER PRIMARY KEY, kind TEXT UNIQUE NOT NULL);
        CREATE TABLE names(
          id INTEGER PRIMARY KEY, name TEXT NOT NULL, norm_delta TEXT, stem_len INTEGER, stem_delta TEXT,
          phonetic TEXT NOT NULL,
          name_norm TEXT AS (coalesce(norm_delta,name)) VIRTUAL,
          variant TEXT AS (CASE WHEN norm_delta IS NULL THEN '' ELSE name END) VIRTUAL,
          stem_norm TEXT AS (coalesce(stem_delta,CASE WHEN stem_len IS NULL THEN name_norm
              ELSE substr(name_norm,1,stem_len) END)) VIRTUAL,
          search_text TEXT AS (CASE WHEN phonetic='' THEN name_norm WHEN name_norm='' THEN phonetic
              ELSE name_norm||' '||phonetic END) VIRTUAL,
          UNIQUE(name_norm,variant));
        CREATE INDEX unusual_stems ON names(stem_delta) WHERE stem_delta IS NOT NULL;
        CREATE TABLE items(
          id INTEGER PRIMARY KEY, dir_id INTEGER NOT NULL REFERENCES dirs(id),
          name_id INTEGER NOT NULL REFERENCES names(id), kind_id INTEGER NOT NULL REFERENCES kinds(id),
          modified REAL NOT NULL, created REAL NOT NULL, size_bytes INTEGER,
          path_override TEXT NOT NULL DEFAULT '', UNIQUE(dir_id,name_id,path_override));
        CREATE INDEX item_nm ON items(name_id,modified DESC,kind_id);
        CREATE INDEX item_kind_mod ON items(kind_id,modified DESC);
        \(timeIndexes)
        CREATE INDEX item_paths ON items(path_override) WHERE path_override<>'';
        CREATE VIEW files AS
          SELECT i.id, i.dir_id, i.name_id, i.kind_id, i.path_override, d.path AS scan_dir,
            CASE WHEN i.path_override<>'' THEN i.path_override ELSE d.path||'/'||n.name END AS path,
            n.name,n.name_norm,n.stem_norm,n.phonetic,n.search_text,k.kind,i.modified,i.created,i.size_bytes
          FROM items i JOIN names n ON n.id=i.name_id JOIN kinds k ON k.id=i.kind_id JOIN dirs d ON d.id=i.dir_id;
        CREATE VIRTUAL TABLE file_fts USING fts5(search_text,content='names',content_rowid='id',tokenize='trigram',columnsize=0);
        CREATE VIRTUAL TABLE short_fts USING fts5(keys,content='',columnsize=0,detail=none,tokenize='ascii');
        """

    // Store literal spelling only once when folding doesn't change it. A
    // normalized stem may differ from a prefix after Unicode normalization.
    static let nameValues = """
        SELECT name,nullif(name_norm,name),
          CASE WHEN stem_norm<>name_norm THEN length(stem_norm) END,
          CASE WHEN stem_norm<>name_norm AND substr(name_norm,1,length(stem_norm)+1)<>stem_norm||'.' THEN stem_norm END,
          phonetic
        """
    static let insertName = """
        INSERT INTO names(name,norm_delta,stem_len,stem_delta,phonetic)
        \(nameValues) FROM (SELECT ? AS name, ? AS name_norm, ? AS stem_norm, ? AS phonetic)
        WHERE true ON CONFLICT(name_norm,variant) DO NOTHING
        """

    // The scan owner and the file's parent normally coincide. Roots and
    // flattened listings retain the exact path instead of guessing its parent.
    static let migrate = """
        INSERT INTO dirs(path,device,inode) SELECT path,device,inode FROM roots;
        INSERT OR IGNORE INTO dirs(path,device,inode) SELECT path,device,inode FROM directories;
        INSERT OR IGNORE INTO dirs(path) SELECT DISTINCT scan_dir FROM legacy_files;
        UPDATE dirs SET parent_id=(SELECT p.id FROM directories x JOIN dirs p ON p.path=x.parent WHERE x.path=dirs.path);
        INSERT INTO kinds(kind) SELECT kind FROM legacy_files GROUP BY kind ORDER BY count(*) DESC;
        INSERT INTO names(name,norm_delta,stem_len,stem_delta,phonetic)
          \(nameValues) FROM legacy_files GROUP BY name ORDER BY name;
        INSERT INTO items(id,dir_id,name_id,kind_id,modified,created,size_bytes,path_override)
          SELECT f.id,d.id,n.id,k.id,f.modified,f.created,f.size_bytes,
                 CASE WHEN f.path=d.path||'/'||f.name THEN '' ELSE f.path END
          FROM legacy_files f JOIN dirs d ON d.path=f.scan_dir JOIN kinds k ON k.kind=f.kind
          JOIN names n ON n.name_norm=f.name_norm AND n.variant=CASE WHEN f.name_norm=f.name THEN '' ELSE f.name END
          ORDER BY f.id;
        UPDATE dirs SET direct_n=(SELECT count(*) FROM items WHERE dir_id=dirs.id AND path_override='');
        INSERT INTO file_fts(file_fts) VALUES('rebuild');
        INSERT INTO short_fts(rowid,keys) SELECT id,filesight_keys(name_norm,phonetic) FROM names ORDER BY id;
        """
    // Probe each id directly. A LEFT JOIN materializes the whole files view
    // and builds a second covering index during the one-time migration.
    static let mismatch = """
        SELECT EXISTS(SELECT 1 FROM legacy_files x WHERE NOT EXISTS (
          SELECT 1 FROM files f WHERE f.id=x.id
            AND f.path IS x.path AND f.scan_dir IS x.scan_dir AND f.name IS x.name
            AND f.name_norm IS x.name_norm AND f.stem_norm IS x.stem_norm
            AND f.search_text IS x.search_text AND f.phonetic IS x.phonetic
            AND f.kind IS x.kind AND f.size_bytes IS x.size_bytes
            AND f.modified IS x.modified AND f.created IS x.created))
        """
    static let optimize = """
        INSERT INTO file_fts(file_fts) VALUES('optimize');
        INSERT INTO short_fts(short_fts) VALUES('optimize');
        """

    private static let releaseReferences = """
        DELETE FROM names WHERE id=old.name_id AND NOT EXISTS (SELECT 1 FROM items WHERE name_id=old.name_id);
        DELETE FROM kinds WHERE id=old.kind_id AND NOT EXISTS (SELECT 1 FROM items WHERE kind_id=old.kind_id);
        """
    // v7 maintained both FTS tables and direct counts once per inserted row.
    // No persisted values change when moving these writes into the batch.
    static let upgradeFromV7 = "DROP TRIGGER names_ai; DROP TRIGGER items_ai;"

    static let triggers = """
        CREATE TRIGGER names_ad AFTER DELETE ON names BEGIN
          INSERT INTO file_fts(file_fts,rowid,search_text) VALUES('delete',old.id,old.search_text);
          INSERT INTO short_fts(short_fts,rowid,keys) VALUES('delete',old.id,filesight_keys(old.name_norm,old.phonetic));
        END;
        CREATE TRIGGER items_ad AFTER DELETE ON items BEGIN
          UPDATE dirs SET direct_n=direct_n-1 WHERE id=old.dir_id AND old.path_override='';
          \(releaseReferences)
        END;
        CREATE TRIGGER items_au AFTER UPDATE OF name_id,kind_id ON items BEGIN
          \(releaseReferences)
        END;
        """
    static let clear = """
        DROP TRIGGER items_au; DROP TRIGGER items_ad;
        DROP TRIGGER names_ad;
        INSERT INTO short_fts(short_fts) VALUES('delete-all');
        INSERT INTO file_fts(file_fts) VALUES('delete-all');
        DELETE FROM items; DELETE FROM names; DELETE FROM kinds; DELETE FROM dirs; DELETE FROM scan_errors;
        DELETE FROM roots; DELETE FROM pending_roots;
        """
}
