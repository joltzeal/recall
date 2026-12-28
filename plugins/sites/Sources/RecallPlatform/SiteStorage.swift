import GRDB

extension Storage {
    static let sitesMigration = Migration("sites.001") { db in
        try db.execute(sql: """
            CREATE TABLE sites_environments (
                id BLOB NOT NULL PRIMARY KEY, revision INTEGER NOT NULL,
                name TEXT NOT NULL, nameKey TEXT NOT NULL UNIQUE, icon TEXT NOT NULL, note TEXT NOT NULL
            );
            CREATE TABLE sites_entries (
                id BLOB NOT NULL PRIMARY KEY, revision INTEGER NOT NULL,
                name TEXT NOT NULL, environment BLOB REFERENCES sites_environments(id),
                local TEXT NOT NULL, remote TEXT NOT NULL, starred INTEGER NOT NULL,
                monitored INTEGER NOT NULL, resumed REAL NOT NULL
            );
            CREATE INDEX sites_group ON sites_entries(environment);
            CREATE TABLE sites_checks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                site BLOB NOT NULL REFERENCES sites_entries(id) ON DELETE CASCADE,
                line TEXT NOT NULL, stamp REAL NOT NULL, code INTEGER, failure TEXT,
                milliseconds INTEGER NOT NULL, since REAL NOT NULL, event INTEGER NOT NULL
            );
            CREATE INDEX sites_history ON sites_checks(site, line, stamp);
            CREATE INDEX sites_expiry ON sites_checks(stamp);
            """)
    }
}
