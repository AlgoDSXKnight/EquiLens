import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

const researchApiUrl = String.fromEnvironment(
  'RESEARCH_API_URL',
  defaultValue: 'http://localhost:8080/api',
);

const portfolioApiUrl = String.fromEnvironment(
  'PORTFOLIO_API_URL',
  defaultValue: 'http://localhost:8081/api',
);

const tokenStorageKey = 'equilens_token';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  var firebaseReady = false;

  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp();
    }
    firebaseReady = true;
  } catch (_) {
    // Firebase is optional for REST-based development.
  }

  final state = EquiLensState(firebaseReady: firebaseReady);
  await state.restoreSession();

  runApp(
    ChangeNotifierProvider.value(
      value: state,
      child: const EquiLensApp(),
    ),
  );
}

// -----------------------------------------------------------------------------
// SECURE TOKEN STORAGE
// -----------------------------------------------------------------------------

abstract class TokenStore {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> delete();
}

class SecureTokenStore implements TokenStore {
  SecureTokenStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read() => _storage.read(key: tokenStorageKey);

  @override
  Future<void> write(String value) =>
      _storage.write(key: tokenStorageKey, value: value);

  @override
  Future<void> delete() => _storage.delete(key: tokenStorageKey);
}

// -----------------------------------------------------------------------------
// API CLIENT
// -----------------------------------------------------------------------------

class ApiException implements Exception {
  const ApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

class UnauthorizedException implements Exception {
  const UnauthorizedException([this.message = 'Unauthorized']);

  final String message;

  @override
  String toString() => message;
}

class ApiClient {
  ApiClient(
    this.baseUrl, {
    TokenStore? tokenStore,
    http.Client? client,
  })  : tokenStore = tokenStore ?? SecureTokenStore(),
        _client = client ?? http.Client();

  final String baseUrl;
  final TokenStore tokenStore;
  final http.Client _client;

  Future<http.Response> request(
    String path, {
    String method = 'GET',
    Object? body,
    bool auth = true,
  }) async {
    final base = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    final route = path.startsWith('/') ? path : '/$path';
    final uri = Uri.parse('$base$route');

    final headers = <String, String>{
      'Accept': 'application/json',
    };

    if (body != null) {
      headers['Content-Type'] = 'application/json';
    }

    if (auth) {
      final token = await tokenStore.read();
      if (token != null && token.isNotEmpty) {
        headers['Authorization'] = 'Bearer $token';
      }
    }

    final encoded = body == null ? null : jsonEncode(body);

    late http.Response response;

    try {
      switch (method.toUpperCase()) {
        case 'POST':
          response = await _client
              .post(uri, headers: headers, body: encoded)
              .timeout(const Duration(seconds: 15));
          break;
        case 'PUT':
          response = await _client
              .put(uri, headers: headers, body: encoded)
              .timeout(const Duration(seconds: 15));
          break;
        case 'PATCH':
          response = await _client
              .patch(uri, headers: headers, body: encoded)
              .timeout(const Duration(seconds: 15));
          break;
        case 'DELETE':
          response = await _client
              .delete(uri, headers: headers, body: encoded)
              .timeout(const Duration(seconds: 15));
          break;
        default:
          response = await _client
              .get(uri, headers: headers)
              .timeout(const Duration(seconds: 15));
      }
    } on TimeoutException {
      throw const ApiException(
        'The server took too long to respond. Check that the backend is running.',
      );
    } on http.ClientException {
      rethrow;
    }

    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const UnauthorizedException('Your session is no longer valid.');
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(
        _responseMessage(response, 'Request failed'),
        statusCode: response.statusCode,
      );
    }

    return response;
  }
}

String _responseMessage(http.Response response, String fallback) {
  try {
    final decoded = jsonDecode(response.body);
    if (decoded is Map<String, dynamic>) {
      final message =
          decoded['message'] ?? decoded['error'] ?? decoded['detail'];
      if (message != null && message.toString().trim().isNotEmpty) {
        return message.toString();
      }
    }
  } catch (_) {
    // The server may return plain text or an empty body.
  }

  return '$fallback (${response.statusCode})';
}

// -----------------------------------------------------------------------------
// APPLICATION STATE
// -----------------------------------------------------------------------------

class EquiLensState extends ChangeNotifier {
  EquiLensState({
    required this.firebaseReady,
    TokenStore? tokenStore,
    ApiClient? researchApi,
    ApiClient? portfolioApi,
  })  : tokenStore = tokenStore ?? SecureTokenStore(),
        researchApi = researchApi ??
            ApiClient(
              researchApiUrl,
              tokenStore: tokenStore,
            ),
        portfolioApi = portfolioApi ??
            ApiClient(
              portfolioApiUrl,
              tokenStore: tokenStore,
            );

  final bool firebaseReady;
  final TokenStore tokenStore;
  final ApiClient researchApi;
  final ApiClient portfolioApi;

  bool signedIn = false;
  bool isAuthenticating = false;

  String? email;
  String? role;
  String? error;

  List<Map<String, dynamic>> companies = [];

  Future<void> login(String email, String password) async {
    await _authenticate(
      '/auth/login',
      {
        'email': email.trim(),
        'password': password,
      },
    );
  }

  Future<void> register(String email, String password) async {
    await _authenticate(
      '/auth/register',
      {
        'email': email.trim(),
        'password': password,
      },
    );
  }

  Future<void> _authenticate(
    String path,
    Map<String, dynamic> body,
  ) async {
    if (isAuthenticating) return;

    isAuthenticating = true;
    error = null;
    notifyListeners();

    try {
      final uri = Uri.parse('$portfolioApiUrl$path');

      late http.Response response;

      try {
        response = await http
            .post(
              uri,
              headers: const {
                'Accept': 'application/json',
                'Content-Type': 'application/json',
              },
              body: jsonEncode(body),
            )
            .timeout(const Duration(seconds: 15));
      } on TimeoutException {
        throw const ApiException(
          'Connection timed out. Check that the portfolio service is running.',
        );
      } on http.ClientException {
        throw const ApiException(
          'Could not connect to the portfolio service. '
          'Check the API URL and Android emulator connection.',
        );
      }

      Map<String, dynamic> data = {};

      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic>) {
          data = decoded;
        }
      } catch (_) {
        // Non-JSON error responses are handled below.
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        final message = data['message'] ??
            data['error'] ??
            (response.statusCode == 401
                ? 'Invalid email or password.'
                : 'Authentication failed (${response.statusCode}).');

        throw ApiException(
          message.toString(),
          statusCode: response.statusCode,
        );
      }

      final token = data['token']?.toString();

      if (token == null || token.isEmpty) {
        throw const ApiException(
          'The server did not return an authentication token.',
        );
      }

      await tokenStore.write(token);

      signedIn = true;
      this.email = data['email']?.toString() ?? body['email']?.toString();
      role = data['role']?.toString();
      error = null;
    } on ApiException catch (e) {
      error = e.message;
      rethrow;
    } catch (e) {
      error = 'Something went wrong: $e';
      rethrow;
    } finally {
      isAuthenticating = false;
      notifyListeners();
    }
  }

  Future<void> restoreSession() async {
    final saved = await tokenStore.read();

    if (saved == null || saved.isEmpty) {
      signedIn = false;
      await loadPublicResearch();
      return;
    }

    try {
      final response = await portfolioApi.request('/auth/me');
      final decoded = jsonDecode(response.body);

      if (decoded is Map<String, dynamic>) {
        email = decoded['email']?.toString();
        role = decoded['role']?.toString();
      }

      signedIn = true;
      error = null;
    } on UnauthorizedException {
      await tokenStore.delete();
      signedIn = false;
      email = null;
      role = null;
      error = null;
    } catch (_) {
      signedIn = false;
      error = 'Unable to verify your saved session. '
          'Check your connection and sign in again if needed.';
    }

    notifyListeners();
    await loadPublicResearch(preserveError: error != null);
  }

  Future<void> loadPublicResearch({bool preserveError = false}) async {
    try {
      final response = await researchApi.request(
        '/companies',
        auth: false,
      );

      final decoded = jsonDecode(response.body);

      final rows = decoded is List
          ? decoded
          : decoded is Map<String, dynamic>
              ? (decoded['content'] ?? decoded['companies'] ?? [])
              : [];

      if (rows is List) {
        companies = rows
            .whereType<Map>()
            .map((row) => Map<String, dynamic>.from(row))
            .toList();
      }

      if (!preserveError) {
        error = null;
      }
    } catch (_) {
      if (!preserveError) {
        error = 'Research service is unavailable. Check that it is running.';
      }
    }

    notifyListeners();
  }

  Future<void> signOut() async {
    await tokenStore.delete();

    signedIn = false;
    email = null;
    role = null;
    error = null;

    notifyListeners();
  }
}

// -----------------------------------------------------------------------------
// APPLICATION
// -----------------------------------------------------------------------------

class EquiLensApp extends StatelessWidget {
  const EquiLensApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'EquiLens',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF126B68),
        ),
        useMaterial3: true,
        inputDecorationTheme: const InputDecorationTheme(
          border: OutlineInputBorder(),
        ),
      ),
      home: const HomeScreen(),
    );
  }
}

// -----------------------------------------------------------------------------
// HOME SCREEN
// -----------------------------------------------------------------------------

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  @override
  Widget build(BuildContext context) {
    final state = context.watch<EquiLensState>();

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'EquiLens',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          TextButton.icon(
            onPressed: () => _showAccountDialog(context),
            icon: Icon(
              state.signedIn ? Icons.account_circle : Icons.login,
            ),
            label: Text(state.signedIn ? 'Account' : 'Sign in'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: state.loadPublicResearch,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.trending_up, size: 36),
                  const SizedBox(height: 16),
                  Text(
                    'Equity research, without the barrier.',
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Explore companies and research. Sign in to access '
                    'your personal account.',
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            if (state.error != null)
              Card(
                color: Theme.of(context).colorScheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(state.error!),
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Companies',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh research',
                  onPressed: state.loadPublicResearch,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            if (state.companies.isEmpty)
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(18),
                  child: Text(
                    'No company data loaded yet. Make sure the research '
                    'service is running, then refresh.',
                  ),
                ),
              )
            else
              ...state.companies.map((company) {
                final symbol = (company['symbol'] ??
                        company['ticker'] ??
                        company['name'] ??
                        'Company')
                    .toString();

                final name = (company['name'] ?? symbol).toString();

                return Card(
                  clipBehavior: Clip.antiAlias,
                  child: ListTile(
                    leading: CircleAvatar(
                      child: Text(
                        symbol.isNotEmpty
                            ? symbol.substring(0, 1).toUpperCase()
                            : 'C',
                      ),
                    ),
                    title: Text(name),
                    subtitle: Text(symbol),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => showDialog<void>(
                      context: context,
                      builder: (dialogContext) => AlertDialog(
                        title: Text(name),
                        content: SingleChildScrollView(
                          child: SelectableText(
                            const JsonEncoder.withIndent('  ').convert(company),
                          ),
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(dialogContext),
                            child: const Text('Close'),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
            const SizedBox(height: 16),
            Card(
              child: ListTile(
                leading: const Icon(Icons.bookmark_outline),
                title: const Text('Watchlist'),
                subtitle: Text(
                  state.signedIn
                      ? 'Your personal watchlist'
                      : 'Sign in to access personal features',
                ),
                onTap: () => _showAccountDialog(context),
              ),
            ),
            Card(
              child: ListTile(
                leading: const Icon(Icons.account_balance_wallet_outlined),
                title: const Text('Portfolio'),
                subtitle: Text(
                  state.signedIn
                      ? 'Your portfolio and transactions'
                      : 'Sign in to access your portfolio',
                ),
                onTap: () => _showAccountDialog(context),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showAccountDialog(BuildContext context) async {
    final state = context.read<EquiLensState>();

    if (state.signedIn) {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Your account'),
          content: Text('Signed in as ${state.email ?? 'your account'}'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
            FilledButton.tonal(
              onPressed: () async {
                await state.signOut();
                if (dialogContext.mounted) {
                  Navigator.pop(dialogContext);
                }
              },
              child: const Text('Sign out'),
            ),
          ],
        ),
      );
      return;
    }

    await showDialog<void>(
      context: context,
      builder: (_) => const AuthDialog(),
    );
  }
}

// -----------------------------------------------------------------------------
// LOGIN AND REGISTRATION DIALOG
// -----------------------------------------------------------------------------

class AuthDialog extends StatefulWidget {
  const AuthDialog({super.key});

  @override
  State<AuthDialog> createState() => _AuthDialogState();
}

class _AuthDialogState extends State<AuthDialog> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _isRegistering = false;
  bool _showPassword = false;
  bool _submitting = false;
  String? _localError;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    if (_submitting) return;

    setState(() {
      _submitting = true;
      _localError = null;
    });

    final state = context.read<EquiLensState>();

    try {
      if (_isRegistering) {
        await state.register(
          _emailController.text,
          _passwordController.text,
        );
      } else {
        await state.login(
          _emailController.text,
          _passwordController.text,
        );
      }

      if (!mounted) return;

      Navigator.of(context).pop();

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _isRegistering ? 'Account created successfully.' : 'Welcome back!',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _localError = e is ApiException
            ? e.message
            : e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return AlertDialog(
      title: Text(_isRegistering ? 'Create your account' : 'Welcome back'),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 420,
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.show_chart, size: 48),
                const SizedBox(height: 12),
                Text(
                  _isRegistering
                      ? 'Create an EquiLens account to get started.'
                      : 'Sign in to access your personal features.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                TextFormField(
                  controller: _emailController,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.email],
                  decoration: const InputDecoration(
                    labelText: 'Email',
                    prefixIcon: Icon(Icons.email_outlined),
                  ),
                  validator: (value) {
                    final email = value?.trim() ?? '';
                    if (email.isEmpty) return 'Enter your email.';
                    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
                        .hasMatch(email)) {
                      return 'Enter a valid email address.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _passwordController,
                  obscureText: !_showPassword,
                  textInputAction: TextInputAction.done,
                  autofillHints: [
                    _isRegistering
                        ? AutofillHints.newPassword
                        : AutofillHints.password,
                  ],
                  onFieldSubmitted: (_) => _submit(),
                  decoration: InputDecoration(
                    labelText: 'Password',
                    prefixIcon: const Icon(Icons.lock_outline),
                    suffixIcon: IconButton(
                      onPressed: () {
                        setState(() => _showPassword = !_showPassword);
                      },
                      icon: Icon(
                        _showPassword ? Icons.visibility_off : Icons.visibility,
                      ),
                    ),
                  ),
                  validator: (value) {
                    final password = value ?? '';
                    if (password.isEmpty) return 'Enter your password.';
                    if (_isRegistering && password.length < 8) {
                      return 'Use at least 8 characters.';
                    }
                    return null;
                  },
                ),
                if (_localError != null) ...[
                  const SizedBox(height: 14),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      _localError!,
                      style: TextStyle(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                TextButton(
                  onPressed: _submitting
                      ? null
                      : () {
                          setState(() {
                            _isRegistering = !_isRegistering;
                            _localError = null;
                          });
                        },
                  child: Text(
                    _isRegistering
                        ? 'Already have an account? Sign in'
                        : 'New to EquiLens? Create an account',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context),
          child: const Text('Continue as guest'),
        ),
        FilledButton(
          onPressed: _submitting ? null : _submit,
          child: _submitting
              ? const SizedBox(
                  height: 18,
                  width: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(_isRegistering ? 'Register' : 'Sign in'),
        ),
      ],
    );
  }
}
