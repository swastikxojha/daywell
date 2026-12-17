# Daywell

Daywell is a personal planner with a Flutter Android and web client and a Python FastAPI backend. It stores planner data in a per-account SQLite database. Local development and a Docker/Caddy deployment path are included.

## Run locally on Windows

1. Start the API in PowerShell:

   ```powershell
   cd backend
   .\run.ps1
   ```

   The script creates a Python virtual environment, installs dependencies, creates a private local signing secret, and starts the API on port 8000. API documentation is at `http://localhost:8000/docs`.

2. In a second PowerShell window, run Flutter in Chrome:

   ```powershell
   cd client
   flutter run -d chrome
   ```

   Android emulators connect to the API at `10.0.2.2:8000`. To run an emulator, use `flutter devices` to find its ID, then run `flutter run -d <emulator-id>`.

3. Create an account. Local development displays the email verification and password reset codes in the app. Configure SMTP in `backend/.env` to send those codes by email.

The local SQLite database is `backend/daywell.db`. Make a consistent snapshot backup with `python backup.py` from the `backend` folder.

## Build the Android app

Build a development APK:

```powershell
cd client
flutter build apk --debug
```

Output: `client\build\app\outputs\flutter-apk\app-debug.apk`.

## Private personal hosting from your Windows computer

This mode keeps the API and SQLite database on your computer while letting your phone sync over the internet without exposing the app publicly or opening router ports. The host computer must stay powered on, awake, connected to the internet, and running Docker Desktop. Devices need Tailscale connected to the same personal tailnet.

1. Install [Tailscale for Windows](https://tailscale.com/download/windows) on the host computer and [Tailscale for Android](https://tailscale.com/download/android) on your phone. Sign both into the same personal tailnet.
2. In the Tailscale admin console, enable MagicDNS and HTTPS certificates. Tailscale Serve uses the host's private tailnet HTTPS name; HTTPS certificate names are published in certificate transparency logs, but access remains restricted to the tailnet.
3. Install and start Docker Desktop. In its settings, enable **Start Docker Desktop when you sign in**.
4. In a PowerShell window at the project root, run:

   ```powershell
   .\scripts\start-personal.ps1
   ```

   On first run, the script creates `.env.personal`, fills in the Tailscale hostname, and generates a private signing secret. No SMTP setup is needed in this private mode: email verification and password reset codes are displayed in the app. This is suitable only while the service is reachable by you over your private Tailscale network. Do not use this code-display mode for a public deployment; production mode requires SMTP. The private environment file is ignored by Git.

5. The script builds and starts the API and web app, binds the local gateway only to `127.0.0.1`, and configures Tailscale Serve. Open the printed `https://...ts.net` address on a device with Tailscale connected.
6. Build an Android APK configured for this private host:

   ```powershell
   .\scripts\build-personal-apk.ps1
   ```

   Install `client\build\app\outputs\flutter-apk\app-debug.apk` on your phone and keep Tailscale connected when you want it to sync. If you have configured Android release signing, pass `-Release` to build the signed release APK.

Android alarms already synchronized to the phone are scheduled as local notifications and can ring while the phone is offline. Changes made while it is offline sync after Tailscale reconnects. The computer must be online for API access, account changes, and cross-device sync. Laptop browser notifications require the browser tab to remain open; remote push notifications are not configured. Routines are marked missed the next time a client syncs with the backend. Back up the planner data regularly with the in-app account export, and keep the export off the host computer.

Make a consistent database backup from the project root with:

```powershell
.\scripts\backup-personal.ps1
```

The script writes a timestamped SQLite snapshot into the ignored `backups` folder. Copy it to a separate drive or device.

To stop the services without deleting the database volume, run:

```powershell
.\scripts\stop-personal.ps1
```

For a release APK, configure Android signing in `client/android/app/build.gradle.kts` and point the build at the deployed HTTPS API:

```powershell
flutter build apk --release --dart-define=API_BASE_URL=https://planner.example.com
```

## Deploy the web app and API

The included Docker Compose setup serves Flutter web and the API behind Caddy with automatic HTTPS.

1. Point a domain’s DNS records to the server and allow inbound ports 80 and 443.
2. Copy `.env.production.example` to `.env.production`. Set `DOMAIN`, generate a long random `DAYWELL_SECRET`, and enter working SMTP credentials.
3. Start the services from the project root:

   ```powershell
   docker compose --env-file .env.production up --build -d
   ```

The API creates the SQLite schema on startup and stores data in a persistent Docker volume. Keep the secret, database volume, and SMTP password private. Back up the `daywell-data` volume regularly. The web app and API use the same domain, so their requests are same-origin.

For an Android release against this server, build with the HTTPS API URL shown above and configure a release signing key. Local debug builds allow HTTP only for the development API.

## Included behavior

- Email/password registration with email verification, password reset, rate limiting, signed 30-day sessions, sign-out revocation, account export and password-confirmed account deletion.
- User-isolated planner data with server-side ownership checks, automatic refresh across signed-in clients, and version checks that ask how to resolve concurrent edits.
- Today, calendar, routine and progress views, with task, event, alarm and routine editing.
- Routine schedules by day interval or completion count across multiple linked routines. Cycles and invalid links are rejected. Past occurrences are marked not done on the next API check; dependent routines prompt the user to keep or pause their schedules.
- Android local alarms with weekday repeats, notification tones, exact-alarm permission and inexact fallback. Laptop browser notifications work while the planner tab remains open.

## Operational limits

The included database is SQLite and suits a single API instance. Back up its persistent volume; use a managed database and deployment monitoring before scaling to multiple API instances. No hosting account, production domain, SMTP credentials, or Android signing key is included, so those must be supplied to go live. Closed-browser push notifications and remote Android push delivery are not configured; web reminders require an open tab, while Android reminders are scheduled locally on the device.
