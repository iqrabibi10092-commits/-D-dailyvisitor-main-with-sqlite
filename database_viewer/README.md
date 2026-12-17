# Daily Visitor – VS Code SQLite Database Viewer

## Database Details
- **Database File**: `daily_visitor.db`
- **Android Package ID**: `com.example.frontend_application`
- **Android Private Path**: `/data/data/com.example.frontend_application/app_flutter/daily_visitor.db`
- **Windows Path**: `C:\Users\<USER>\Documents\daily_visitor.db`
- **Initialization**: Created automatically on first app launch by `LocalDatabaseManager.instance.getDatabase()` in `lib/main.dart`, creating all 23 tables and seeding `Services`, `SubService`, and `AppSettings`.

## Important Note
`frontend_application/database_viewer/daily_visitor.db` is an **exported snapshot** of your app's database.
- Reading or querying it in VS Code is completely safe and never alters the app's live database.
- Any edits made inside VS Code only affect this exported copy, **not** the database inside your Android/Windows app.
- Re-run `.\database_viewer\pull_database.ps1` after using the app to refresh the snapshot.

## Quick Start
1. Run the Flutter app (`flutter run` or `flutter run -d windows`) and sign up / log in / use features.
2. *(Recommended on Android)* Close or background the app so SQLite flushes pending WAL writes.
3. From `frontend_application/`, run:
   ```powershell
   .\database_viewer\pull_database.ps1
   ```
4. In VS Code:
   - Press `Ctrl+Shift+P` → **`SQLite: Open Database`** → select `frontend_application/database_viewer/daily_visitor.db`.
   - Expand **SQLITE EXPLORER** in the left sidebar to browse all 23 tables and their rows.
   - Open any `.sql` file in `database_viewer/queries/`, highlight a query, and right-click → **`Run Selected Query`** (or **`Run Query`**).
