import Foundation
import GRDB

extension Storage {
    static let assistantMigration = Migration("assistant.001") { db in
        try db.execute(sql: """
            CREATE TABLE assistant_book (
                singleton INTEGER PRIMARY KEY CHECK (singleton = 1), body BLOB NOT NULL,
                telegram_offset INTEGER NOT NULL DEFAULT 0, checked REAL
            );
            CREATE TABLE assistant_schedule (
                job TEXT PRIMARY KEY NOT NULL, due REAL, fingerprint TEXT
            );
            CREATE TABLE assistant_runs (
                id TEXT PRIMARY KEY NOT NULL, job TEXT NOT NULL, status TEXT NOT NULL,
                body BLOB NOT NULL, unread INTEGER NOT NULL, notify REAL,
                stamp REAL NOT NULL, remote_id INTEGER, event TEXT UNIQUE,
                lease REAL, attempt TEXT, budget_day TEXT
            );
            CREATE INDEX assistant_history ON assistant_runs(job, stamp);
            CREATE INDEX assistant_pending ON assistant_runs(status, lease);
            CREATE INDEX assistant_unread ON assistant_runs(unread, stamp);
            CREATE INDEX assistant_delivery ON assistant_runs(notify);
            CREATE INDEX assistant_budget ON assistant_runs(budget_day);
            CREATE INDEX assistant_remote ON assistant_runs(remote_id);
            """)
    }
}
