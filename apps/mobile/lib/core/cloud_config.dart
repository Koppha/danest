/// Supabase project that holds the off-device copies of encrypted backups.
///
/// Both values are meant to ship inside the app: the anon key only lets a
/// caller *try* to sign in. What protects the files is the storage bucket's
/// policies (signed-in users only) with public sign-ups turned off, so the
/// one account the owner created is the only way in — and every file is
/// encrypted with the backup password before it leaves the device anyway.
///
/// Defaults point at the production project ("Koppha's Project"); the key is
/// its *publishable* key, which is public by design. Override at build time
/// with `--dart-define=SUPABASE_URL=... --dart-define=SUPABASE_ANON_KEY=...`
/// (e.g. a test project). Never put the secret key here.
const supabaseUrl = String.fromEnvironment('SUPABASE_URL', defaultValue: 'https://cibdlsceqsqqwffsxbyl.supabase.co');
const supabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY', defaultValue: 'sb_publishable_XFptN8-lt9k6dvl6vjZOWA_cFux-U6C');
const supabaseBackupBucket = 'backups';

bool get cloudBackupAvailable => supabaseUrl.isNotEmpty && supabaseAnonKey.isNotEmpty;

/// The PowerSync instance that keeps every device's database in step,
/// backed by the same Supabase project (PowerSync project "DaNest",
/// Development instance). Public like the Supabase URL — devices still
/// need the cloud login to connect. Override with
/// `--dart-define=POWERSYNC_URL=...`; an empty value turns sync off.
const powerSyncUrl = String.fromEnvironment('POWERSYNC_URL', defaultValue: 'https://6b2bc32e4a1ea46d8add137c.powersync.journeyapps.com');

bool get cloudSyncAvailable => cloudBackupAvailable && powerSyncUrl.isNotEmpty;
