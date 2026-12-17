import 'dart:convert';
import 'dart:math';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import 'notification_schedule.dart';
import 'routine_schedule.dart';

const ink = Color(0xFF26382F);
const moss = Color(0xFF537B65);
const paper = Color(0xFFF4F5F0);
const storage = FlutterSecureStorage();
final notifications = FlutterLocalNotificationsPlugin();
Window? _windowsAppWindow;
TrayIcon? _windowsTrayIcon;
Menu? _windowsTrayMenu;
bool _windowsAppExiting = false;
const apiOverride = String.fromEnvironment('API_BASE_URL');

String get apiBase => apiOverride.isNotEmpty
    ? apiOverride
    : (kIsWeb ? 'http://127.0.0.1:8000' : 'http://10.0.2.2:8000');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await _initNotifications();
  runApp(const DaywellApp());
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_initializeWindowsTray());
    });
  }
}

Future<void> _initializeWindowsTray() async {
  try {
    final window = WindowManager.instance.getCurrent();
    final tray = TrayIcon.create();
    final icon = ImageAsset.fromAsset('assets/daywell.ico');
    final menu = Menu.create();
    if (window == null || tray == null || icon == null || menu == null) {
      tray?.dispose();
      menu?.dispose();
      return;
    }
    _windowsAppWindow = window;
    _windowsTrayIcon = tray;
    _windowsTrayMenu = menu;
    tray.icon = icon;
    tray.setTooltip('Daywell is syncing');

    final openItem = MenuItem.createWithLabelAndType(
      'Open Daywell',
      MenuItemType.normal,
    );
    final exitItem = MenuItem.createWithLabelAndType(
      'Exit Daywell',
      MenuItemType.normal,
    );
    if (openItem == null || exitItem == null) return;
    openItem.addListener((event) {
      if (event is MenuItemClickedEvent) unawaited(_showWindowsApp());
    });
    exitItem.addListener((event) {
      if (event is MenuItemClickedEvent) unawaited(_exitWindowsApp());
    });
    menu.addItem(openItem);
    menu.addSeparator();
    menu.addItem(exitItem);
    tray.setContextMenu(menu);
    tray.setContextMenuTrigger(ContextMenuTrigger.rightClicked);
    tray.addListener((event) {
      if (event is TrayIconClickedEvent ||
          event is TrayIconDoubleClickedEvent) {
        unawaited(_showWindowsApp());
      }
    });
    tray.setVisible(true);
    window.addListener((event) {
      if (event is WindowCloseRequestedEvent && !_windowsAppExiting) {
        event.request.cancel();
        window.hide();
      }
    });
  } catch (_) {
    // If Windows cannot create a tray icon, keep the normal window close behavior.
    _windowsTrayIcon?.dispose();
    _windowsTrayMenu?.dispose();
    _windowsTrayIcon = null;
    _windowsTrayMenu = null;
    _windowsAppWindow = null;
  }
}

Future<void> _showWindowsApp() async {
  final window = _windowsAppWindow;
  if (window == null) return;
  window.show();
  window.focus();
}

Future<void> _exitWindowsApp() async {
  _windowsAppExiting = true;
  _windowsTrayIcon?.setVisible(false);
  _windowsAppWindow?.close();
}

Future<void> _initNotifications() async {
  tzdata.initializeTimeZones();
  // Schedule one-shot local times by converting the device's local DateTime
  // to its UTC instant; UTC avoids depending on a timezone database plugin.
  tz.setLocalLocation(tz.UTC);
  const android = AndroidInitializationSettings('@mipmap/ic_launcher');
  const windows = WindowsInitializationSettings(
    appName: 'Daywell',
    appUserModelId: 'com.swastik.daywell',
    guid: '97f75f75-96d2-47c2-a702-d72d6283ff25',
    groupName: 'Daywell',
  );
  const settings = InitializationSettings(
    android: android,
    iOS: DarwinInitializationSettings(),
    windows: windows,
  );
  await notifications.initialize(settings: settings);
  final androidApi = notifications
      .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin
      >();
  await androidApi?.requestNotificationsPermission();
}

class Api {
  String? token;
  Future<Map<String, dynamic>> _send(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final headers = <String, String>{'Content-Type': 'application/json'};
    if (token != null) headers['Authorization'] = 'Bearer $token';
    late http.Response response;
    try {
      final uri = Uri.parse('$apiBase$path');
      if (method == 'GET') {
        response = await http
            .get(uri, headers: headers)
            .timeout(const Duration(seconds: 12));
      } else if (method == 'POST') {
        response = await http
            .post(uri, headers: headers, body: jsonEncode(body))
            .timeout(const Duration(seconds: 12));
      } else if (method == 'PUT') {
        response = await http
            .put(uri, headers: headers, body: jsonEncode(body))
            .timeout(const Duration(seconds: 12));
      } else {
        response = await http
            .delete(
              uri,
              headers: headers,
              body: body == null ? null : jsonEncode(body),
            )
            .timeout(const Duration(seconds: 12));
      }
    } catch (e) {
      throw Exception(
        'Could not reach Daywell API at $apiBase. Start the backend and check the API address.',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      String message = 'Request failed (${response.statusCode})';
      Object? detail;
      try {
        detail = jsonDecode(response.body)['detail'];
        if (detail is String) message = detail;
        if (detail is Map) message = detail['message']?.toString() ?? message;
      } catch (_) {}
      throw ApiException(response.statusCode, message, detail);
    }
    if (response.body.isEmpty) return {};
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> auth(
    String route,
    String email,
    String password,
  ) => _send(
    'POST',
    '/auth/$route',
    body: {'email': email, 'password': password},
  );
  Future<Map<String, dynamic>> items() => _send(
    'GET',
    '/items?today=${DateFormat('yyyy-MM-dd').format(DateTime.now())}',
  );
  Future<Map<String, dynamic>> put(
    Map<String, dynamic> item, {
    int? baseUpdatedAt,
  }) async {
    // The nullable collection entry keeps a new item distinct from a stale edit.
    // ignore: use_null_aware_elements
    final request = {
      'id': item['id'],
      'kind': item['kind'],
      'payload': item['payload'],
      'baseUpdatedAt': ?baseUpdatedAt,
    };
    return _send(
      'PUT',
      '/items/${Uri.encodeComponent(item['id'])}',
      body: request,
    );
  }

  Future<void> delete(String id, {int? baseUpdatedAt}) async => _send(
    'DELETE',
    '/items/${Uri.encodeComponent(id)}${baseUpdatedAt == null ? '' : '?baseUpdatedAt=$baseUpdatedAt'}',
  );
  Future<Map<String, dynamic>> exportAccount() =>
      _send('GET', '/account/export');
  Future<void> deleteAccount(String password) async =>
      _send('DELETE', '/account', body: {'password': password});
  Future<Map<String, dynamic>> resolveMissedRoutine(String id, String choice) =>
      _send(
        'POST',
        '/routines/${Uri.encodeComponent(id)}/resolve-missed',
        body: {'choice': choice},
      );
}

class ApiException implements Exception {
  const ApiException(this.statusCode, this.message, this.detail);
  final int statusCode;
  final String message;
  final Object? detail;
  @override
  String toString() => message;
}

class DaywellApp extends StatelessWidget {
  const DaywellApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Daywell',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      useMaterial3: true,
      scaffoldBackgroundColor: paper,
      colorScheme: ColorScheme.fromSeed(seedColor: moss, surface: Colors.white),
      fontFamily: 'Roboto',
      appBarTheme: const AppBarTheme(
        backgroundColor: paper,
        foregroundColor: ink,
        elevation: 0,
      ),
    ),
    home: const SessionGate(),
  );
}

class SessionGate extends StatefulWidget {
  const SessionGate({super.key});
  @override
  State<SessionGate> createState() => _SessionGateState();
}

class _SessionGateState extends State<SessionGate> {
  final api = Api();
  String? email;
  bool loading = true;
  @override
  void initState() {
    super.initState();
    _restore();
  }

  Future<void> _restore() async {
    api.token = await storage.read(key: 'daywell_token');
    final cachedEmail = await storage.read(key: 'daywell_email');
    if (api.token != null) {
      try {
        final me = await api._send('GET', '/auth/me');
        email = me['email'] as String;
        await storage.write(key: 'daywell_email', value: email);
      } on ApiException catch (e) {
        if (e.statusCode == 401) {
          await storage.delete(key: 'daywell_token');
          await storage.delete(key: 'daywell_email');
          api.token = null;
        } else {
          email = cachedEmail;
        }
      } catch (_) {
        email = cachedEmail;
      }
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> _signedIn(String token, String userEmail) async {
    await storage.write(key: 'daywell_token', value: token);
    await storage.write(key: 'daywell_email', value: userEmail);
    api.token = token;
    if (mounted) setState(() => email = userEmail);
  }

  Future<void> _signOut() async {
    try {
      await api._send('POST', '/auth/logout');
    } catch (_) {}
    await storage.delete(key: 'daywell_token');
    await storage.delete(key: 'daywell_email');
    api.token = null;
    if (mounted) setState(() => email = null);
  }

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator(color: moss)),
      );
    }
    return email == null
        ? AuthPage(api: api, onSignedIn: _signedIn)
        : PlannerPage(api: api, email: email!, onSignOut: _signOut);
  }
}

class AuthPage extends StatefulWidget {
  const AuthPage({super.key, required this.api, required this.onSignedIn});
  final Api api;
  final Future<void> Function(String, String) onSignedIn;
  @override
  State<AuthPage> createState() => _AuthPageState();
}

class _AuthPageState extends State<AuthPage> {
  final email = TextEditingController(), password = TextEditingController();
  bool create = false, busy = false, showPassword = false;
  String? error;
  Future<void> submit() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final address = email.text.trim();
      if (create) {
        final result = await widget.api.auth(
          'register',
          address,
          password.text,
        );
        final session = await _verificationDialog(
          address,
          result['development_code'] as String?,
        );
        if (session != null) {
          await widget.onSignedIn(
            session['access_token'] as String,
            session['email'] as String,
          );
        }
      } else {
        final result = await widget.api.auth('login', address, password.text);
        await widget.onSignedIn(
          result['access_token'] as String,
          result['email'] as String,
        );
      }
    } catch (e) {
      if (e is ApiException && e.statusCode == 403 && !create) {
        try {
          final resent = await widget.api._send(
            'POST',
            '/auth/resend-verification',
            body: {'email': email.text.trim()},
          );
          final session = await _verificationDialog(
            email.text.trim(),
            resent['development_code'] as String?,
          );
          if (session != null) {
            await widget.onSignedIn(
              session['access_token'] as String,
              session['email'] as String,
            );
          }
        } catch (verificationError) {
          if (mounted) setState(() => error = verificationError.toString());
        }
      } else if (mounted) {
        setState(() => error = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<Map<String, dynamic>?> _verificationDialog(
    String address,
    String? developmentCode,
  ) async {
    final code = TextEditingController(text: developmentCode ?? '');
    return showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Verify your email'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Enter the six digit code sent to $address.'),
            if (developmentCode != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  'Local development code: $developmentCode',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: moss,
                  ),
                ),
              ),
            TextField(
              controller: code,
              keyboardType: TextInputType.number,
              maxLength: 6,
              decoration: const InputDecoration(labelText: 'Verification code'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              try {
                final session = await widget.api._send(
                  'POST',
                  '/auth/verify-email',
                  body: {'email': address, 'code': code.text.trim()},
                );
                if (ctx.mounted) Navigator.pop(ctx, session);
              } catch (e) {
                if (ctx.mounted) {
                  ScaffoldMessenger.of(ctx)
                      .showSnackBar(SnackBar(content: Text(e.toString())));
                }
              }
            },
            child: const Text('Verify'),
          ),
        ],
      ),
    );
  }

  Future<void> forgotPassword() async {
    final address = email.text.trim();
    if (address.isEmpty) {
      setState(() => error = 'Enter your email address first.');
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    final code = TextEditingController(),
        nextPassword = TextEditingController();
    try {
      final result = await widget.api._send(
        'POST',
        '/auth/password-reset/request',
        body: {'email': address},
      );
      if (!mounted) return;
      if (result['development_code'] != null) {
        code.text = result['development_code'] as String;
      }
      final changed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Reset password'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Enter the code sent to your email and choose a new password.',
              ),
              if (result['development_code'] != null)
                Text(
                  'Local code: ${result['development_code']}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: moss,
                  ),
                ),
              TextField(
                controller: code,
                keyboardType: TextInputType.number,
                maxLength: 6,
                decoration: const InputDecoration(labelText: 'Reset code'),
              ),
              TextField(
                controller: nextPassword,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'New password (10+ characters)',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                try {
                  await widget.api._send(
                    'POST',
                    '/auth/password-reset/confirm',
                    body: {
                      'email': address,
                      'code': code.text.trim(),
                      'new_password': nextPassword.text,
                    },
                  );
                  if (ctx.mounted) Navigator.pop(ctx, true);
                } catch (e) {
                  if (ctx.mounted) {
                    ScaffoldMessenger.of(ctx)
                        .showSnackBar(SnackBar(content: Text(e.toString())));
                  }
                }
              },
              child: const Text('Update password'),
            ),
          ],
        ),
      );
      if (changed == true && mounted) {
        setState(
          () => error = 'Password updated. Sign in with your new password.',
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => error = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 58,
                  height: 58,
                  decoration: BoxDecoration(
                    color: moss,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Icon(
                    Icons.spa_rounded,
                    color: Colors.white,
                    size: 31,
                  ),
                ),
                const SizedBox(height: 34),
                const Text(
                  'Make space for\nwhat matters.',
                  style: TextStyle(
                    fontSize: 38,
                    height: 1.08,
                    fontWeight: FontWeight.w700,
                    color: ink,
                    letterSpacing: -1.2,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  create
                      ? 'Create your personal planner account.'
                      : 'Sign in to pick up where your day left off.',
                  style: const TextStyle(
                    fontSize: 16,
                    color: Color(0xFF778078),
                  ),
                ),
                const SizedBox(height: 30),
                _field(email, 'Email address', Icons.alternate_email_rounded),
                const SizedBox(height: 12),
                TextField(
                  controller: password,
                  obscureText: !showPassword,
                  decoration: InputDecoration(
                    labelText: 'Password',
                    prefixIcon: const Icon(Icons.lock_outline),
                    suffixIcon: IconButton(
                      icon: Icon(
                        showPassword ? Icons.visibility_off : Icons.visibility,
                      ),
                      onPressed: () =>
                          setState(() => showPassword = !showPassword),
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                ),
                if (!create)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: busy ? null : forgotPassword,
                      child: const Text('Forgot password?'),
                    ),
                  ),
                if (create)
                  const Padding(
                    padding: EdgeInsets.only(top: 7),
                    child: Text(
                      'Use at least 10 characters.',
                      style: TextStyle(color: Colors.black54),
                    ),
                  ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      error!,
                      style: const TextStyle(color: Colors.red),
                    ),
                  ),
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  height: 54,
                  child: FilledButton(
                    onPressed: busy ? null : submit,
                    style: FilledButton.styleFrom(backgroundColor: ink),
                    child: busy
                        ? const SizedBox(
                            height: 20,
                            width: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : Text(
                            create ? 'Create account' : 'Sign in',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                  ),
                ),
                const SizedBox(height: 14),
                Center(
                  child: TextButton(
                    onPressed: () => setState(() {
                      create = !create;
                      error = null;
                    }),
                    child: Text(
                      create
                          ? 'Already have an account? Sign in'
                          : 'New here? Create an account',
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                const Text(
                  'Your planner syncs through your Daywell server. Routines and schedules stay tied to your account.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Color(0xFF8A918B), height: 1.45),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  Widget _field(TextEditingController c, String label, IconData icon) =>
      TextField(
        controller: c,
        keyboardType: TextInputType.emailAddress,
        autocorrect: false,
        decoration: InputDecoration(
          labelText: label,
          prefixIcon: Icon(icon),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
        ),
      );
}

class PlannerPage extends StatefulWidget {
  const PlannerPage({
    super.key,
    required this.api,
    required this.email,
    required this.onSignOut,
  });
  final Api api;
  final String email;
  final Future<void> Function() onSignOut;
  @override
  State<PlannerPage> createState() => _PlannerPageState();
}

class _PlannerPageState extends State<PlannerPage> {
  List<Map<String, dynamic>> data = [];
  bool busy = true;
  bool _loading = false;
  String? error;
  String? notificationError;
  int? pendingReminderCount;
  DateTime clockNow = DateTime.now();
  DateTime? lastNotificationRetry;
  int tab = 0;
  DateTime month = DateTime(DateTime.now().year, DateTime.now().month);
  DateTime selected = DateTime.now();
  Timer? webTimer;
  Timer? syncTimer;
  Timer? clockTimer;
  final Set<String> webFired = {};
  final Set<String> activeMissedPrompts = {};
  final tabs = const ['Today', 'Calendar', 'Routines', 'Progress'];
  @override
  void initState() {
    super.initState();
    clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final now = DateTime.now();
      final oldDay = DateTime(clockNow.year, clockNow.month, clockNow.day);
      final newDay = DateTime(now.year, now.month, now.day);
      setState(() {
        clockNow = now;
        if (tab == 0 &&
            oldDay != newDay &&
            selected.year == oldDay.year &&
            selected.month == oldDay.month &&
            selected.day == oldDay.day) {
          selected = now;
          month = DateTime(now.year, now.month);
        }
      });
    });
    if (kIsWeb) {
      webTimer = Timer.periodic(
        const Duration(seconds: 20),
        (_) => _checkWebReminders(),
      );
    }
    syncTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      if (mounted && !busy) load(quiet: true);
    });
    load();
  }

  @override
  void dispose() {
    webTimer?.cancel();
    syncTimer?.cancel();
    clockTimer?.cancel();
    super.dispose();
  }

  Future<void> load({bool quiet = false}) async {
    if (_loading || (busy && quiet)) return;
    _loading = true;
    if (!quiet) {
      setState(() {
        busy = true;
        error = null;
      });
    }
    List<String> prompts = [];
    var changed = false;
    try {
      final result = await widget.api.items();
      final next = (result['items'] as List).cast<Map<String, dynamic>>();
      prompts = List<String>.from(result['pendingPrompts'] ?? []);
      changed = jsonEncode(data) != jsonEncode(next);
      data = next;
      if (mounted) {
        setState(() {
          busy = false;
          error = null;
        });
      }
    } catch (e) {
      _loading = false;
      if (e is ApiException && e.statusCode == 401) {
        await widget.onSignOut();
        return;
      }
      if (!quiet && mounted) {
        setState(() {
          busy = false;
          error = e.toString().replaceFirst('Exception: ', '');
        });
      }
      return;
    }
    _loading = false;
    for (final id in prompts) {
      if (mounted) await _promptDependents(id);
    }
    if (changed && !kIsWeb) {
      for (final item in data.where(
        (item) => ['alarm', 'routine'].contains(item['kind']),
      )) {
        try {
          await _schedule(item);
        } catch (e) {
          notificationError = e.toString().replaceFirst('Exception: ', '');
        }
      }
    }
    if (!kIsWeb) await _refreshNotificationStatus(retryIfEmpty: !changed);
  }

  Future<void> _refreshNotificationStatus({bool retryIfEmpty = false}) async {
    final targets = data.where((item) {
      if (!['alarm', 'routine'].contains(item['kind'])) return false;
      final payload = item['payload'] as Map<String, dynamic>;
      if (payload['paused'] == true) return false;
      final target = _windowsDesktop ? 'laptop' : 'mobile';
      return List<String>.from(payload['notifyOn'] ?? ['mobile', 'laptop'])
          .contains(target);
    }).toList();
    final retryDue =
        lastNotificationRetry == null ||
        DateTime.now().difference(lastNotificationRetry!) >=
            const Duration(minutes: 2);
    try {
      var pending = await notifications.pendingNotificationRequests();
      if (retryIfEmpty && targets.isNotEmpty && pending.isEmpty && retryDue) {
        lastNotificationRetry = DateTime.now();
        for (final item in targets) {
          try {
            await _schedule(item);
          } catch (e) {
            notificationError = e.toString().replaceFirst('Exception: ', '');
          }
        }
        pending = await notifications.pendingNotificationRequests();
      }
      if (mounted) {
        setState(() {
          pendingReminderCount = pending.length;
          if (pending.isNotEmpty) notificationError = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          notificationError = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  Future<void> _sendTestNotification() async {
    try {
      await notifications.show(
        id: 2147480999,
        title: 'Daywell test reminder',
        body: 'Notifications are working on this device.',
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            'daywell-test',
            'Daywell notification test',
            importance: Importance.max,
            priority: Priority.high,
          ),
          windows: WindowsNotificationDetails(),
        ),
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Test notification sent. Check the notification area.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Could not send a test notification: '
              '${e.toString().replaceFirst('Exception: ', '')}',
            ),
          ),
        );
      }
    }
  }

  List<Map<String, dynamic>> get routines =>
      data.where((x) => x['kind'] == 'routine').toList();
  List<Map<String, dynamic>> get todayItems => data.where((x) {
    final p = x['payload'] as Map<String, dynamic>;
    return x['kind'] != 'preferences' &&
        (p['date'] == null ||
            p['date'] == DateFormat('yyyy-MM-dd').format(selected) ||
            x['kind'] == 'routine');
  }).toList();
  String _newId() =>
      '${DateTime.now().microsecondsSinceEpoch}${Random().nextInt(9999)}';
  Future<void> saveItem(
    String kind,
    Map<String, dynamic> payload, {
    String? id,
    bool askExact = false,
  }) async {
    final itemId = id ?? _newId();
    final index = data.indexWhere((x) => x['id'] == itemId);
    final existing = index < 0 ? null : data[index];
    var item = <String, dynamic>{
      'id': itemId,
      'kind': kind,
      'payload': payload,
    };
    Map<String, dynamic> saved;
    try {
      saved = await widget.api.put(
        item,
        baseUpdatedAt: existing?['updatedAt'] as int?,
      );
    } on ApiException catch (e) {
      final detail = e.detail;
      if (e.statusCode != 409 ||
          detail is! Map ||
          detail['current'] is! Map ||
          existing == null) {
        rethrow;
      }
      final remote = Map<String, dynamic>.from(detail['current'] as Map);
      if (!mounted) return;
      final keepLocal = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('This item changed elsewhere'),
          content: Text(
            '“${(remote['payload'] as Map)['title'] ?? 'This item'}” has a newer edit from another device. Choose which version to keep.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Use other device'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Keep my edit'),
            ),
          ],
        ),
      );
      if (keepLocal != true) {
        setState(() {
          data[index] = remote;
        });
        return;
      }
      saved = await widget.api.put(
        item,
        baseUpdatedAt: remote['updatedAt'] as int,
      );
    }
    item = {...item, 'updatedAt': saved['updatedAt']};
    setState(() {
      if (index < 0) {
        data = [item, ...data];
      } else {
        data[index] = item;
      }
    });
    if (kind == 'alarm' || (kind == 'routine' && payload['time'] != null)) {
      await _schedule(item, askExact: askExact);
    }
    if (kind == 'routine') {
      final linked = routines.where(
        (routine) => List<String>.from(
          (routine['payload'] as Map)['dependencyIds'] ?? [],
        ).contains(item['id']),
      );
      for (final dependent in linked) {
        await _schedule(dependent);
      }
    }
  }

  Future<void> removeItem(Map<String, dynamic> item) async {
    final id = item['id'] as String;
    try {
      await widget.api.delete(id, baseUpdatedAt: item['updatedAt'] as int?);
    } on ApiException catch (e) {
      final detail = e.detail;
      if (e.statusCode != 409 || detail is! Map || detail['current'] is! Map) {
        rethrow;
      }
      final current = Map<String, dynamic>.from(detail['current'] as Map);
      if (!mounted) return;
      final deleteAnyway = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('This item changed elsewhere'),
          content: const Text(
            'Another device updated this item. Delete the newer version too?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep item'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete anyway'),
            ),
          ],
        ),
      );
      if (deleteAnyway != true) {
        final index = data.indexWhere((row) => row['id'] == id);
        if (index >= 0) setState(() => data[index] = current);
        return;
      }
      await widget.api.delete(id, baseUpdatedAt: current['updatedAt'] as int);
    }
    await _cancelScheduled(item);
    setState(() => data.removeWhere((x) => x['id'] == id));
  }

  Future<void> _safeRemove(Map<String, dynamic> item) async {
    try {
      await removeItem(item);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
        );
      }
    }
  }

  bool get _windowsDesktop =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
  int _notificationId(String itemId, int suffix) =>
      stableNotificationBaseId(itemId) + suffix;
  Future<void> _cancelScheduled(Map<String, dynamic> item) async {
    final itemId = item['id'] as String;
    if (!_windowsDesktop) {
      for (var suffix = 0; suffix <= 7; suffix++) {
        await notifications.cancel(id: itemId.hashCode + suffix);
      }
    }
    var last = 7;
    if (_windowsDesktop) {
      last = 0;
      if (item['kind'] == 'routine') last = 25;
      if (item['kind'] == 'alarm') last = 182;
    }
    for (var suffix = 0; suffix <= last; suffix++) {
      await notifications.cancel(id: _notificationId(itemId, suffix));
    }
  }

  Future<void> _schedule(
    Map<String, dynamic> item, {
    bool askExact = false,
  }) async {
    if (kIsWeb) return;
    final p = item['payload'] as Map<String, dynamic>;
    final windowsDesktop = _windowsDesktop;
    await _cancelScheduled(item);
    if (item['kind'] == 'routine' && p['paused'] == true) return;
    final notificationTarget = windowsDesktop ? 'laptop' : 'mobile';
    if (!List<String>.from(p['notifyOn'] ?? ['mobile', 'laptop'])
        .contains(notificationTarget)) {
      return;
    }
    final value =
        (p['date'] ?? DateFormat('yyyy-MM-dd').format(DateTime.now()))
            as String;
    final time = (p['time'] ?? '09:00') as String;
    final parts = time.split(':').map(int.parse).toList();
    final dayParts = value.split('-').map(int.parse).toList();
    final localTime = DateTime(
      dayParts[0],
      dayParts[1],
      dayParts[2],
      parts[0],
      parts[1],
    );
    final weekdays = List<int>.from(p['weekdays'] ?? []);
    final android = notifications
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (askExact) await android?.requestExactAlarmsPermission();
    final tone = p['tone'] as String? ?? 'default';
    final androidDetails = AndroidNotificationDetails(
      'daywell-$tone',
      'Daywell ${tone == 'default' ? 'alarms' : '$tone tone'}',
      channelDescription: 'Your scheduled alarms and routine reminders',
      importance: Importance.max,
      priority: Priority.high,
      sound: tone == 'soft'
          ? const RawResourceAndroidNotificationSound('daywell_soft')
          : tone == 'chime'
          ? const RawResourceAndroidNotificationSound('daywell_chime')
          : null,
    );
    final details = NotificationDetails(
      android: androidDetails,
      windows: const WindowsNotificationDetails(),
    );
    Future<void> scheduleAt(
      DateTime local, {
      int suffix = 0,
      DateTimeComponents? repeat,
    }) async {
      final when = tz.TZDateTime.from(local.toUtc(), tz.UTC);
      if (when.isBefore(tz.TZDateTime.now(tz.UTC))) return;
      Future<void> scheduleNotification(AndroidScheduleMode mode) =>
          notifications.zonedSchedule(
            id: _notificationId(item['id'] as String, suffix),
            title: p['title'] as String? ?? 'Daywell reminder',
            body: p['note'] as String? ?? 'It’s time.',
            scheduledDate: when,
            notificationDetails: details,
            androidScheduleMode: mode,
            payload: item['id'] as String,
            matchDateTimeComponents: windowsDesktop ? null : repeat,
          );
      try {
        await scheduleNotification(AndroidScheduleMode.exactAllowWhileIdle);
      } catch (_) {
        await scheduleNotification(AndroidScheduleMode.inexactAllowWhileIdle);
      }
    }

    if (item['kind'] == 'alarm' && weekdays.isNotEmpty) {
      for (
        var weekdayIndex = 0;
        weekdayIndex < weekdays.length;
        weekdayIndex++
      ) {
        final weekday = weekdays[weekdayIndex];
        final nextOccurrences = upcomingWeeklyOccurrences(
          now: DateTime.now(),
          startDate: localTime,
          weekday: weekday,
          hour: parts[0],
          minute: parts[1],
          count: windowsDesktop ? 26 : 1,
        );
        if (windowsDesktop) {
          for (
            var occurrence = 0;
            occurrence < nextOccurrences.length;
            occurrence++
          ) {
            await scheduleAt(
              nextOccurrences[occurrence],
              suffix: 1 + weekdayIndex * 26 + occurrence,
            );
          }
        } else {
          await scheduleAt(
            nextOccurrences.single,
            suffix: weekday,
            repeat: DateTimeComponents.dayOfWeekAndTime,
          );
        }
      }
    } else if (item['kind'] == 'routine') {
      if (_todayStatus(item) == 'done') return;
      final now = DateTime.now();
      var firstCandidate = DateTime(
        now.year,
        now.month,
        now.day,
        parts[0],
        parts[1],
      );
      if (!firstCandidate.isAfter(now)) {
        firstCandidate = firstCandidate.add(const Duration(days: 1));
      }
      var occurrence = 0;
      for (
        var offset = 0;
        offset <= 366 && occurrence < (windowsDesktop ? 26 : 1);
        offset++
      ) {
        final candidate = firstCandidate.add(Duration(days: offset));
        if (_routineDueOn(item, candidate)) {
          await scheduleAt(candidate, suffix: occurrence);
          occurrence++;
          if (!windowsDesktop) break;
        }
      }
    } else {
      await scheduleAt(localTime);
    }
  }

  Future<void> _checkWebReminders() async {
    if (!mounted) return;
    final now = DateTime.now();
    final date = DateFormat('yyyy-MM-dd').format(now);
    final time = DateFormat('HH:mm').format(now);
    final web = notifications
        .resolvePlatformSpecificImplementation<
          WebFlutterLocalNotificationsPlugin
        >();
    if (web == null ||
        web.permissionStatus != WebNotificationPermission.granted) {
      return;
    }
    for (final item in data.where(
      (item) => ['alarm', 'routine'].contains(item['kind']),
    )) {
      final p = item['payload'] as Map<String, dynamic>;
      if (!List<String>.from(p['notifyOn'] ?? ['mobile', 'laptop'])
              .contains('laptop') ||
          p['time'] != time) {
        continue;
      }
      if (item['kind'] == 'routine' && p['paused'] == true) continue;
      if (item['kind'] == 'alarm') {
        final weekdays = List<int>.from(p['weekdays'] ?? []);
        if (weekdays.isEmpty
            ? p['date'] != date
            : !weekdays.contains(now.weekday)) {
          continue;
        }
      } else if (!_routineDueOn(item, now)) {
        continue;
      }
      final key = '${item['id']}:$date:$time';
      if (webFired.add(key)) {
        await notifications.show(
          id: item['id'].hashCode,
          title: p['title'] as String? ?? 'Daywell reminder',
          body: p['note'] as String? ?? 'It’s time.',
          payload: item['id'] as String,
        );
      }
    }
  }

  Future<void> toggleDone(Map<String, dynamic> item, bool done) async {
    try {
      await _changeDone(item, done);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
        );
      }
    }
  }

  Future<void> _changeDone(Map<String, dynamic> item, bool done) async {
    final p = Map<String, dynamic>.from(item['payload'] as Map);
    if (item['kind'] == 'routine') {
      final history = List<String>.from(p['history'] ?? []);
      final day = DateFormat('yyyy-MM-dd').format(DateTime.now());
      history.removeWhere((x) => x.startsWith('$day:'));
      history.add('$day:${done ? 'done' : 'missed'}');
      p['history'] = history;
    } else {
      p['done'] = done;
    }
    await saveItem(item['kind'] as String, p, id: item['id'] as String);
    if (item['kind'] == 'routine' && !done) {
      await _promptDependents(item['id'] as String);
    }
  }

  Future<void> _setRoutinePaused(Map<String, dynamic> item, bool paused) async {
    final payload = Map<String, dynamic>.from(item['payload'] as Map)
      ..['paused'] = paused;
    try {
      await saveItem('routine', payload, id: item['id'] as String);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
        );
      }
    }
  }

  Future<bool> _promptDependents(String routineId) async {
    if (!activeMissedPrompts.add(routineId)) return false;
    try {
      final affected = routines
          .where(
            (r) =>
                List<String>.from((r['payload'] as Map)['dependencyIds'] ?? [])
                    .contains(routineId) &&
                (r['payload'] as Map)['paused'] != true,
          )
          .toList();
      if (affected.isEmpty) {
        await widget.api.resolveMissedRoutine(routineId, 'keep');
        return true;
      }
      final choice = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (context) => PopScope(
          canPop: false,
          child: AlertDialog(
            title: const Text('This affects other routines'),
            content: Text(
              '${affected.map((r) => (r['payload'] as Map)['title']).join(', ')} depend on this routine. What should happen to their schedules?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, 'keep'),
                child: const Text('Keep schedules'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, 'pause'),
                child: const Text('Pause dependent routines'),
              ),
            ],
          ),
        ),
      );
      if (choice == null) return false;
      final result = await widget.api.resolveMissedRoutine(routineId, choice);
      final updates = (result['affected'] as List).cast<Map<String, dynamic>>();
      for (final update in updates) {
        final index = data.indexWhere((row) => row['id'] == update['id']);
        if (index >= 0) {
          setState(
            () => data[index] = {
              ...data[index],
              'payload': update['payload'],
              'updatedAt': update['updatedAt'],
            },
          );
          if (!kIsWeb) await _schedule(data[index]);
        }
      }
      return true;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
        );
      }
      return false;
    } finally {
      activeMissedPrompts.remove(routineId);
    }
  }

  Future<void> createDialog(String kind, {Map<String, dynamic>? item}) async {
    final old = item == null
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(item['payload'] as Map);
    final title = TextEditingController(text: old['title'] as String? ?? ''),
        note = TextEditingController(text: old['note'] as String? ?? '');
    final interval = TextEditingController(text: '${old['intervalDays'] ?? 3}'),
        count = TextEditingController(text: '${old['afterCount'] ?? 1}');
    final timeParts = (old['time'] as String? ?? '10:00')
        .split(':')
        .map((part) => int.tryParse(part) ?? 0)
        .toList();
    TimeOfDay time = TimeOfDay(
      hour: timeParts[0].clamp(0, 23),
      minute: timeParts.length > 1 ? timeParts[1].clamp(0, 59) : 0,
    );
    String tone = old['tone'] as String? ?? 'default';
    String mode = old['scheduleMode'] as String? ?? 'interval';
    final dependencies = Set<String>.from(old['dependencyIds'] ?? []);
    final weekdays = Set<int>.from(old['weekdays'] ?? []);
    final notifyOn = Set<String>.from(old['notifyOn'] ?? ['mobile', 'laptop']);
    const dayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final form = GlobalKey<FormState>();
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) => AlertDialog(
          title: Text(
            '${item == null ? 'New' : 'Edit'} ${kind == 'task'
                ? 'task'
                : kind == 'alarm'
                ? 'alarm'
                : kind == 'event'
                ? 'event'
                : 'routine'}',
          ),
          content: SizedBox(
            width: 430,
            child: SingleChildScrollView(
              child: Form(
                key: form,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextFormField(
                      controller: title,
                      autofocus: true,
                      decoration: const InputDecoration(
                        labelText: 'What do you want to do?',
                      ),
                      validator: (v) =>
                          v == null || v.trim().isEmpty ? 'Add a title' : null,
                    ),
                    if (kind == 'task' || kind == 'event')
                      TextField(
                        controller: note,
                        decoration: const InputDecoration(
                          labelText: 'Notes (optional)',
                        ),
                      ),
                    if (kind == 'routine' || kind == 'alarm') ...[
                      const SizedBox(height: 10),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text('Reminder time'),
                        subtitle: Text(time.format(ctx)),
                        trailing: const Icon(Icons.schedule),
                        onTap: () async {
                          final chosen = await showTimePicker(
                            context: ctx,
                            initialTime: time,
                          );
                          if (chosen != null) setModal(() => time = chosen);
                        },
                      ),
                    ],
                    if (kind == 'alarm') ...[
                      DropdownButtonFormField<String>(
                        initialValue: tone,
                        decoration: const InputDecoration(
                          labelText: 'Ringtone',
                        ),
                        items: const [
                          DropdownMenuItem(
                            value: 'default',
                            child: Text('Default'),
                          ),
                          DropdownMenuItem(
                            value: 'soft',
                            child: Text('Soft bell'),
                          ),
                          DropdownMenuItem(
                            value: 'chime',
                            child: Text('Chime'),
                          ),
                        ],
                        onChanged: (v) => setModal(() => tone = v ?? 'default'),
                      ),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 12, bottom: 4),
                          child: Text(
                            'Repeat on',
                            style: Theme.of(ctx).textTheme.labelLarge,
                          ),
                        ),
                      ),
                      Wrap(
                        spacing: 4,
                        children: List<Widget>.generate(
                          7,
                          (i) => FilterChip(
                            label: Text(dayNames[i]),
                            selected: weekdays.contains(i + 1),
                            onSelected: (v) => setModal(() {
                              v ? weekdays.add(i + 1) : weekdays.remove(i + 1);
                            }),
                          ),
                        ),
                      ),
                    ],
                    if (kind == 'alarm' || kind == 'routine') ...[
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 12, bottom: 4),
                          child: Text(
                            'Notify me on',
                            style: Theme.of(ctx).textTheme.labelLarge,
                          ),
                        ),
                      ),
                      Wrap(
                        spacing: 8,
                        children: [
                          FilterChip(
                            label: const Text('Mobile'),
                            selected: notifyOn.contains('mobile'),
                            onSelected: (v) => setModal(() {
                              v
                                  ? notifyOn.add('mobile')
                                  : notifyOn.remove('mobile');
                            }),
                          ),
                          FilterChip(
                            label: const Text('Laptop'),
                            selected: notifyOn.contains('laptop'),
                            onSelected: (v) => setModal(() {
                              v
                                  ? notifyOn.add('laptop')
                                  : notifyOn.remove('laptop');
                            }),
                          ),
                        ],
                      ),
                    ],
                    if (kind == 'routine') ...[
                      DropdownButtonFormField<String>(
                        initialValue: mode,
                        decoration: const InputDecoration(
                          labelText: 'Repeat rule',
                        ),
                        items: const [
                          DropdownMenuItem(
                            value: 'interval',
                            child: Text('Every set number of days'),
                          ),
                          DropdownMenuItem(
                            value: 'dependency',
                            child: Text('After linked routines are done'),
                          ),
                        ],
                        onChanged: (v) =>
                            setModal(() => mode = v ?? 'interval'),
                      ),
                      if (mode == 'interval')
                        TextFormField(
                          controller: interval,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Every how many days?',
                          ),
                          validator: (v) => (int.tryParse(v ?? '') ?? 0) < 1
                              ? 'Enter at least 1 day'
                              : null,
                        ),
                      if (mode == 'dependency') ...[
                        TextFormField(
                          controller: count,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'After this many completions',
                          ),
                          validator: (v) => (int.tryParse(v ?? '') ?? 0) < 1
                              ? 'Enter at least 1 completion'
                              : null,
                        ),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 14, bottom: 4),
                            child: Text(
                              'Count completions from',
                              style: Theme.of(ctx).textTheme.labelLarge,
                            ),
                          ),
                        ),
                        ...routines
                            .where((r) => r['id'] != item?['id'])
                            .map(
                              (r) => CheckboxListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                value: dependencies.contains(r['id']),
                                title: Text(
                                  (r['payload'] as Map)['title'] as String? ??
                                      'Routine',
                                ),
                                onChanged: (v) => setModal(() {
                                  v == true
                                      ? dependencies.add(r['id'] as String)
                                      : dependencies.remove(r['id']);
                                }),
                              ),
                            ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                if (!form.currentState!.validate()) return;
                if (kIsWeb &&
                    (kind == 'alarm' || kind == 'routine') &&
                    notifyOn.contains('laptop')) {
                  final web = notifications
                      .resolvePlatformSpecificImplementation<
                        WebFlutterLocalNotificationsPlugin
                      >();
                  if (web != null &&
                      web.permissionStatus !=
                          WebNotificationPermission.granted) {
                    await web.requestNotificationsPermission();
                  }
                }
                if (kind == 'routine' &&
                    mode == 'dependency' &&
                    dependencies.isEmpty) {
                  if (ctx.mounted) {
                    ScaffoldMessenger.of(ctx).showSnackBar(
                      const SnackBar(
                        content: Text('Choose at least one linked routine'),
                      ),
                    );
                  }
                  return;
                }
                final p = <String, dynamic>{
                  'title': title.text.trim(),
                  'note': note.text.trim(),
                  'date':
                      old['date'] ?? DateFormat('yyyy-MM-dd').format(selected),
                  'time':
                      '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}',
                  'notifyOn': notifyOn.toList(),
                };
                if (kind == 'routine') {
                  p['scheduleMode'] = mode;
                  p['intervalDays'] = int.tryParse(interval.text) ?? 3;
                  p['afterCount'] = int.tryParse(count.text) ?? 1;
                  p['dependencyIds'] = dependencies.toList();
                  p['history'] = old['history'] ?? <String>[];
                  p['startDate'] = old['startDate'] ?? p['date'];
                  if (old['paused'] == true) p['paused'] = true;
                }
                if (kind == 'task') p['done'] = old['done'] ?? false;
                if (kind == 'alarm') {
                  p['weekdays'] = weekdays.toList();
                  p['tone'] = tone;
                }
                if (!ctx.mounted) return;
                Navigator.pop(ctx);
                try {
                  await saveItem(
                    kind,
                    p,
                    id: item?['id'] as String?,
                    askExact: kind == 'alarm' || kind == 'routine',
                  );
                } catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context)
                        .showSnackBar(SnackBar(content: Text(e.toString())));
                  }
                }
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width > 850;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: moss,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(Icons.spa, size: 20, color: Colors.white),
            ),
            const SizedBox(width: 10),
            const Text(
              'Daywell',
              style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: -.4),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: load,
            icon: const Icon(Icons.sync),
          ),
          PopupMenuButton<String>(
            onSelected: _accountAction,
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'email',
                enabled: false,
                child: Text(widget.email),
              ),
              const PopupMenuItem(
                value: 'export',
                child: Text('Export my data'),
              ),
              const PopupMenuItem(
                value: 'delete',
                child: Text('Delete account'),
              ),
              const PopupMenuItem(value: 'logout', child: Text('Sign out')),
            ],
          ),
        ],
      ),
      body: Row(
        children: [
          if (isWide)
            NavigationRail(
              selectedIndex: tab,
              onDestinationSelected: (v) => setState(() => tab = v),
              labelType: NavigationRailLabelType.all,
              destinations: const [
                NavigationRailDestination(
                  icon: Icon(Icons.today_outlined),
                  selectedIcon: Icon(Icons.today),
                  label: Text('Today'),
                ),
                NavigationRailDestination(
                  icon: Icon(Icons.calendar_month_outlined),
                  selectedIcon: Icon(Icons.calendar_month),
                  label: Text('Calendar'),
                ),
                NavigationRailDestination(
                  icon: Icon(Icons.loop_outlined),
                  selectedIcon: Icon(Icons.loop),
                  label: Text('Routines'),
                ),
                NavigationRailDestination(
                  icon: Icon(Icons.insights_outlined),
                  selectedIcon: Icon(Icons.insights),
                  label: Text('Progress'),
                ),
              ],
            ),
          Expanded(
            child: busy
                ? const Center(child: CircularProgressIndicator(color: moss))
                : error != null
                ? _errorView()
                : RefreshIndicator(onRefresh: load, child: _page()),
          ),
        ],
      ),
      bottomNavigationBar: isWide
          ? null
          : NavigationBar(
              selectedIndex: tab,
              onDestinationSelected: (v) => setState(() => tab = v),
              destinations: const [
                NavigationDestination(
                  icon: Icon(Icons.today_outlined),
                  selectedIcon: Icon(Icons.today),
                  label: 'Today',
                ),
                NavigationDestination(
                  icon: Icon(Icons.calendar_month_outlined),
                  selectedIcon: Icon(Icons.calendar_month),
                  label: 'Calendar',
                ),
                NavigationDestination(
                  icon: Icon(Icons.loop_outlined),
                  selectedIcon: Icon(Icons.loop),
                  label: 'Routines',
                ),
                NavigationDestination(
                  icon: Icon(Icons.insights_outlined),
                  selectedIcon: Icon(Icons.insights),
                  label: 'Progress',
                ),
              ],
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _addMenu(),
        backgroundColor: ink,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('Add'),
      ),
    );
  }

  Widget _errorView() => ListView(
    padding: const EdgeInsets.all(24),
    children: [
      const SizedBox(height: 100),
      const Icon(Icons.cloud_off, size: 44, color: moss),
      const SizedBox(height: 12),
      Text(error!, textAlign: TextAlign.center),
      const SizedBox(height: 12),
      Center(
        child: OutlinedButton(onPressed: load, child: const Text('Try again')),
      ),
    ],
  );
  Future<void> _accountAction(String action) async {
    if (action == 'logout') {
      await widget.onSignOut();
      return;
    }
    if (action == 'export') {
      try {
        final export = await widget.api.exportAccount();
        await Clipboard.setData(
          ClipboardData(
            text: const JsonEncoder.withIndent('  ').convert(export),
          ),
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Your account export was copied to the clipboard.'),
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(e.toString())));
        }
      }
      return;
    }
    final password = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete your account?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'This permanently deletes your planner data. Enter your password to confirm.',
            ),
            TextField(
              controller: password,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Password'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            child: const Text('Delete account'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await widget.api.deleteAccount(password.text);
      await widget.onSignOut();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.toString())));
      }
    }
  }

  Widget _page() => ListView(
    padding: const EdgeInsets.fromLTRB(20, 14, 20, 100),
    children: [
      if (tab == 0) _today(),
      if (tab == 1) _calendar(),
      if (tab == 2) _routinePage(),
      if (tab == 3) _progress(),
      const SizedBox(height: 20),
      Center(
        child: Text(
          'Signed in · ${widget.email}',
          style: const TextStyle(color: Colors.black38, fontSize: 12),
        ),
      ),
    ],
  );
  Widget _today() {
    final day = DateFormat('EEEE, MMMM d').format(clockNow);
    final tasks = todayItems
        .where((i) => ['task', 'event', 'alarm'].contains(i['kind']))
        .toList();
    final dueRoutines = routines
        .where((r) => _routineDueOn(r, selected))
        .toList();
    final complete =
        tasks.where((i) => (i['payload'] as Map)['done'] == true).length +
        dueRoutines.where((i) => _todayStatus(i) == 'done').length;
    final total = tasks.length + dueRoutines.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              day,
              style: const TextStyle(color: moss, fontWeight: FontWeight.w700),
            ),
            Text(
              DateFormat('h:mm:ss a').format(clockNow),
              style: const TextStyle(color: moss, fontWeight: FontWeight.w800),
            ),
          ],
        ),
        if (!kIsWeb) ...[const SizedBox(height: 10), _notificationStatus()],
        const SizedBox(height: 7),
        const Text(
          'A day with intention.',
          style: TextStyle(
            fontSize: 32,
            fontWeight: FontWeight.w800,
            color: ink,
            letterSpacing: -1,
          ),
        ),
        const SizedBox(height: 18),
        _progressCard(complete, total),
        const SizedBox(height: 24),
        _section('Today’s plan', '$complete of $total complete'),
        if (tasks.isEmpty && dueRoutines.isEmpty)
          _empty(
            'A little breathing room.',
            'Add a task, routine or reminder to begin.',
          )
        else ...[
          ...tasks.map(_itemCard),
          if (dueRoutines.isNotEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 12, bottom: 4),
              child: Text(
                'ROUTINES',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1,
                  fontSize: 11,
                  color: moss,
                ),
              ),
            ),
          ...dueRoutines.map(_routineCard),
        ],
      ],
    );
  }

  Widget _notificationStatus() {
    final target = _windowsDesktop ? 'laptop' : 'mobile';
    final activeCount = data.where((item) {
      if (!['alarm', 'routine'].contains(item['kind'])) return false;
      final payload = item['payload'] as Map<String, dynamic>;
      return payload['paused'] != true &&
          List<String>.from(payload['notifyOn'] ?? ['mobile', 'laptop'])
              .contains(target);
    }).length;
    final message = notificationError != null
        ? 'Reminder scheduling needs attention: $notificationError'
        : pendingReminderCount == null
        ? 'Checking reminders on this device…'
        : activeCount == 0
        ? 'No active reminders are set to notify on this device.'
        : pendingReminderCount == 0
        ? 'No upcoming reminders are queued on this device.'
        : '$activeCount active reminders · $pendingReminderCount upcoming alerts queued';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: notificationError != null || pendingReminderCount == 0
            ? const Color(0xFFFFF1E6)
            : const Color(0xFFE7EDE6),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            notificationError != null || pendingReminderCount == 0
                ? Icons.notifications_off_outlined
                : Icons.notifications_active_outlined,
            size: 18,
            color: moss,
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(message, style: const TextStyle(fontSize: 12))),
          if (activeCount > 0 &&
              (pendingReminderCount == 0 || notificationError != null))
            TextButton(
              onPressed: () async {
                lastNotificationRetry = null;
                notificationError = null;
                for (final item in data.where((item) {
                  if (!['alarm', 'routine'].contains(item['kind'])) {
                    return false;
                  }
                  final payload = item['payload'] as Map<String, dynamic>;
                  return payload['paused'] != true &&
                      List<String>.from(
                        payload['notifyOn'] ?? ['mobile', 'laptop'],
                      ).contains(target);
                })) {
                  try {
                    await _schedule(item);
                  } catch (e) {
                    notificationError = e.toString().replaceFirst(
                      'Exception: ',
                      '',
                    );
                  }
                }
                await _refreshNotificationStatus(retryIfEmpty: true);
              },
              child: const Text('Retry'),
            ),
          IconButton(
            tooltip: 'Send test notification',
            onPressed: _sendTestNotification,
            icon: const Icon(Icons.notifications_active_outlined, size: 18),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  String _todayStatus(Map<String, dynamic> item) =>
      routineStatusOn(item, DateTime.now());
  bool _routineDueOn(Map<String, dynamic> item, DateTime day) =>
      routineDueOn(item, routines, day);
  Widget _progressCard(int complete, int total) => Container(
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: const Color(0xFFE7EDE6),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                total == 0 ? 'A fresh start' : '$complete/$total checked off',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: ink,
                ),
              ),
              const SizedBox(height: 5),
              const Text(
                'Small steps count.',
                style: TextStyle(color: Color(0xFF66756A)),
              ),
            ],
          ),
        ),
        SizedBox(
          width: 50,
          height: 50,
          child: CircularProgressIndicator(
            value: total == 0 ? 0 : complete / total,
            strokeWidth: 6,
            backgroundColor: Colors.white,
            color: moss,
          ),
        ),
      ],
    ),
  );
  Widget _calendar() {
    final first = DateTime(month.year, month.month, 1);
    final start = first.subtract(Duration(days: first.weekday % 7));
    final rows = List<Widget>.generate(6, (row) {
      return Row(
        children: List<Widget>.generate(7, (col) {
          final day = start.add(Duration(days: row * 7 + col));
          final chosen = DateUtils.isSameDay(day, selected);
          final dayString = DateFormat('yyyy-MM-dd').format(day);
          final has = data.any(
            (item) => (item['payload'] as Map)['date'] == dayString,
          );
          return Expanded(
            child: InkWell(
              onTap: () => setState(() => selected = day),
              child: Container(
                height: 42,
                margin: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  color: chosen ? ink : Colors.transparent,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      '${day.day}',
                      style: TextStyle(
                        color: chosen
                            ? Colors.white
                            : (day.month == month.month ? ink : Colors.black26),
                      ),
                    ),
                    if (has)
                      Container(
                        width: 4,
                        height: 4,
                        decoration: BoxDecoration(
                          color: chosen ? Colors.white : moss,
                          shape: BoxShape.circle,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        }),
      );
    });
    final agenda = data.where(
      (item) =>
          ['task', 'event', 'alarm'].contains(item['kind']) &&
          (item['payload'] as Map)['date'] ==
              DateFormat('yyyy-MM-dd').format(selected),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Your calendar',
          style: TextStyle(
            fontSize: 30,
            fontWeight: FontWeight.w800,
            color: ink,
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            IconButton(
              onPressed: () =>
                  setState(() => month = DateTime(month.year, month.month - 1)),
              icon: const Icon(Icons.chevron_left),
            ),
            Text(
              DateFormat('MMMM yyyy').format(month),
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 17),
            ),
            IconButton(
              onPressed: () =>
                  setState(() => month = DateTime(month.year, month.month + 1)),
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        const Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            Text('S'),
            Text('M'),
            Text('T'),
            Text('W'),
            Text('T'),
            Text('F'),
            Text('S'),
          ],
        ),
        const SizedBox(height: 8),
        ...rows,
        const SizedBox(height: 22),
        _section(DateFormat('EEEE, MMM d').format(selected), 'Selected day'),
        ...agenda.map(_itemCard),
      ],
    );
  }

  Widget _routinePage() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Text(
        'Routines that fit your rhythm',
        style: TextStyle(
          fontSize: 29,
          fontWeight: FontWeight.w800,
          color: ink,
          height: 1.05,
        ),
      ),
      const SizedBox(height: 8),
      const Text(
        'Set a simple cadence or link a routine to completions from others.',
        style: TextStyle(color: Colors.black54),
      ),
      const SizedBox(height: 18),
      if (routines.isEmpty)
        _empty(
          'Start with one routine',
          'You can make it repeat every few days or depend on other routines.',
        )
      else
        ...routines.map(_routineCard),
    ],
  );
  Widget _progress() {
    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    int done = 0, missed = 0;
    for (final r in routines) {
      for (final h in List<String>.from(
        (r['payload'] as Map)['history'] ?? [],
      )) {
        if (h.startsWith('$today:done')) done++;
        if (h.startsWith('$today:missed')) missed++;
      }
    }
    final tasksDone = data
        .where(
          (i) => i['kind'] == 'task' && (i['payload'] as Map)['done'] == true,
        )
        .length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Your progress',
          style: TextStyle(
            fontSize: 30,
            fontWeight: FontWeight.w800,
            color: ink,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          DateFormat('EEEE, MMMM d').format(DateTime.now()),
          style: const TextStyle(color: Colors.black54),
        ),
        const SizedBox(height: 20),
        _stat('Routines completed today', '$done', Icons.check_circle_outline),
        _stat('Marked not done', '$missed', Icons.radio_button_unchecked),
        _stat('Tasks completed', '$tasksDone', Icons.task_alt),
        const SizedBox(height: 14),
        _progressCard(
          done + tasksDone,
          routines.length + data.where((i) => i['kind'] == 'task').length,
        ),
      ],
    );
  }

  Widget _stat(String title, String value, IconData icon) => Card(
    color: Colors.white,
    child: ListTile(
      leading: Icon(icon, color: moss),
      title: Text(title),
      trailing: Text(
        value,
        style: const TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w800,
          color: ink,
        ),
      ),
    ),
  );
  Widget _section(String title, String subtitle) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w800,
            color: ink,
          ),
        ),
        Text(
          subtitle,
          style: const TextStyle(color: Colors.black45, fontSize: 12),
        ),
      ],
    ),
  );
  Widget _itemCard(Map<String, dynamic> item) {
    final p = item['payload'] as Map<String, dynamic>;
    final done = p['done'] == true;
    final title = p['title'] as String? ?? 'Untitled';
    final kind = item['kind'] as String;
    return Card(
      color: Colors.white,
      margin: const EdgeInsets.only(bottom: 9),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(17)),
      child: ListTile(
        leading: kind == 'task'
            ? Checkbox(
                value: done,
                onChanged: (v) => toggleDone(item, v ?? false),
                activeColor: moss,
              )
            : Icon(
                kind == 'alarm' ? Icons.alarm : Icons.event_outlined,
                color: moss,
              ),
        title: Text(
          title,
          style: TextStyle(
            fontWeight: FontWeight.w700,
            decoration: done ? TextDecoration.lineThrough : null,
          ),
        ),
        subtitle: Text(
          '${kind[0].toUpperCase()}${kind.substring(1)}${p['time'] == null ? '' : ' · ${p['time']}'}${(p['note'] as String? ?? '').isEmpty ? '' : ' · ${p['note']}'}',
        ),
        trailing: PopupMenuButton<String>(
          onSelected: (v) {
            if (v == 'delete') _safeRemove(item);
            if (v == 'edit') createDialog(kind, item: item);
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'edit', child: Text('Edit')),
            PopupMenuItem(value: 'delete', child: Text('Delete')),
          ],
        ),
      ),
    );
  }

  Widget _routineCard(Map<String, dynamic> item) {
    final payload = item['payload'] as Map<String, dynamic>;
    final status = _todayStatus(item);
    final dependencyIds = List<String>.from(payload['dependencyIds'] ?? []);
    final dependencyNames = dependencyIds
        .map(
          (id) =>
              routines
                  .where((r) => r['id'] == id)
                  .map((r) => (r['payload'] as Map)['title'])
                  .firstOrNull ??
              'Linked routine',
        )
        .join(' + ');
    final cadence = payload['scheduleMode'] == 'dependency'
        ? 'After ${payload['afterCount']} completion(s) · $dependencyNames'
        : 'Every ${payload['intervalDays'] ?? 3} days · ${payload['time'] ?? ''}';
    final menuItems = <PopupMenuEntry<String>>[
      const PopupMenuItem(value: 'done', child: Text('Mark done')),
      const PopupMenuItem(value: 'missed', child: Text('Mark not done')),
      const PopupMenuItem(value: 'edit', child: Text('Edit routine')),
      if (payload['paused'] == true)
        const PopupMenuItem(value: 'resume', child: Text('Resume routine'))
      else
        const PopupMenuItem(value: 'pause', child: Text('Pause routine')),
      const PopupMenuItem(value: 'delete', child: Text('Delete')),
    ];
    return Card(
      color: Colors.white,
      margin: const EdgeInsets.only(bottom: 9),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(17)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          children: [
            Icon(
              Icons.loop,
              color: payload['paused'] == true ? Colors.orange : moss,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    payload['title'] as String? ?? 'Routine',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  Text(
                    payload['paused'] == true ? 'Paused · $cadence' : cadence,
                    maxLines: 2,
                    style: const TextStyle(fontSize: 12, color: Colors.black54),
                  ),
                ],
              ),
            ),
            if (status == 'done') const Icon(Icons.check_circle, color: moss),
            if (status == 'missed')
              const Padding(
                padding: EdgeInsets.only(right: 4),
                child: Text(
                  'Not done',
                  style: TextStyle(color: Colors.deepOrange, fontSize: 12),
                ),
              ),
            PopupMenuButton<String>(
              onSelected: (value) {
                if (value == 'edit') {
                  createDialog('routine', item: item);
                } else if (value == 'delete') {
                  _safeRemove(item);
                } else if (value == 'pause') {
                  _setRoutinePaused(item, true);
                } else if (value == 'resume') {
                  _setRoutinePaused(item, false);
                } else {
                  toggleDone(item, value == 'done');
                }
              },
              itemBuilder: (_) => menuItems,
            ),
          ],
        ),
      ),
    );
  }

  Widget _empty(String title, String subtitle) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(24),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(18),
    ),
    child: Column(
      children: [
        const Icon(Icons.wb_sunny_outlined, color: moss, size: 30),
        const SizedBox(height: 10),
        Text(
          title,
          style: const TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 17,
            color: ink,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          subtitle,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.black54),
        ),
      ],
    ),
  );
  Future<void> _addMenu() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Wrap(
          children: [
            for (final e in const [
              ('task', 'Add a task', Icons.check_box_outlined),
              ('routine', 'Add a routine', Icons.loop),
              ('alarm', 'Add an alarm', Icons.alarm),
              ('event', 'Add a calendar event', Icons.event_outlined),
            ])
              ListTile(
                leading: Icon(e.$3, color: moss),
                title: Text(e.$2),
                onTap: () => Navigator.pop(ctx, e.$1),
              ),
          ],
        ),
      ),
    );
    if (choice != null) await createDialog(choice);
  }
}
