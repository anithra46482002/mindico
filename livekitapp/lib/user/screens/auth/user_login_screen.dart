import 'package:livekitapp/core/theme/app_theme.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:livekitapp/common/utils/auth_validators.dart';
import 'package:livekitapp/common/utils/fade_page_route.dart';
import 'package:livekitapp/common/utils/friendly_error.dart';
import 'package:livekitapp/common/widgets/onboarding_screen.dart';
import 'package:livekitapp/common/widgets/pill_message.dart';
import 'package:livekitapp/core/network/local_storage.dart';
import 'package:livekitapp/core/network/user_data_cache.dart';
import 'package:livekitapp/core/network/chat_storage.dart';
import 'package:livekitapp/user/repository/user_repository.dart';
import 'package:livekitapp/user/screens/auth/user_register_screen.dart';
import 'package:livekitapp/user/screens/auth/user_forgot_password_screen.dart';
import 'package:livekitapp/user/screens/auth/user_profile_setup_screen.dart';
import 'package:livekitapp/user/screens/user_main_screen.dart';
import 'package:livekitapp/user/services/phone_auth_service.dart';

class UserLoginScreen extends StatefulWidget {
  const UserLoginScreen({super.key});

  @override
  State<UserLoginScreen> createState() => _UserLoginScreenState();
}

class _UserLoginScreenState extends State<UserLoginScreen> {
  final _identifierController = TextEditingController();
  final _passwordController = TextEditingController();
  final _repository = UserRepository();
  final _localStorage = LocalStorage();
  bool _loading = false;
  bool _googleLoading = false;
  bool _obscurePassword = true;
  @override
  void dispose() {
    _identifierController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    final input = _identifierController.text.trim();
    final phone = PhoneAuthService.normalize(input);
    final error = phoneNumberError(input, normalizedPhone: phone);
    if (error != null) {
      _showMessage(error);
      return;
    }

    setState(() => _loading = true);
    try {
      final auth = await _repository.loginInitiate(
        phone,
        _passwordController.text,
      );
      UserDataCache().clear();
      await ChatStorage().clearAll();
      await _localStorage.saveSession(auth.token, auth.id, auth.name);
      final fcmToken = await FirebaseMessaging.instance.getToken();
      if (fcmToken != null) {
        await _repository.updateFcmToken(auth.token, fcmToken);
      }
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const UserMainScreen()),
        (route) => false,
      );
    } catch (e) {
      if (!mounted) return;
      _showMessage(friendlyError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _showMessage(String message) {
    PillMessage.show(context, message);
  }

  Future<void> _signInWithGoogle() async {
    setState(() => _googleLoading = true);
    try {
      final googleSignIn = GoogleSignIn.instance;
      await googleSignIn.initialize(
        // Web OAuth client (client_type 3 in google-services.json). Required
        // on Android for the sign-in flow to complete and for a non-null
        // idToken to come back from `authentication`.
        serverClientId:
            '668212292389-j0q7p7afpbo53k5gqhotgcbegnsf6q25.apps.googleusercontent.com',
      );
      final googleAccount = await googleSignIn.authenticate();
      final googleAuth = googleAccount.authentication;
      final credential = GoogleAuthProvider.credential(
        idToken: googleAuth.idToken,
      );
      final userCredential = await FirebaseAuth.instance.signInWithCredential(
        credential,
      );
      final firebaseIdToken = await userCredential.user!.getIdToken();
      final result = await _repository.signInWithGoogle(firebaseIdToken!);
      final auth = result.auth;
      UserDataCache().clear();
      await ChatStorage().clearAll();
      await _localStorage.saveSession(auth.token, auth.id, auth.name);
      final fcmToken = await FirebaseMessaging.instance.getToken();
      if (fcmToken != null) {
        await _repository.updateFcmToken(auth.token, fcmToken);
      }
      if (!mounted) return;
      // A first-time Google account has no username or display name yet, so
      // it goes through the same profile step a phone sign-up does. Returning
      // users go straight in.
      if (result.profileComplete) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const UserMainScreen()),
          (route) => false,
        );
      } else {
        Navigator.of(context).push(
          fadeRoute(
            UserProfileSetupScreen(
              existingSessionToken: auth.token,
              initialDisplayName: auth.name,
            ),
          ),
        );
      }
    } on GoogleSignInException catch (e) {
      if (!mounted) return;
      // A true user cancel (tapping outside the picker) has no description.
      // Failures that happen mid-flow (bad config, reauth failure, etc.) can
      // also carry the `canceled` code on Android, but come with a
      // description - those should be surfaced, not swallowed.
      if (e.code == GoogleSignInExceptionCode.canceled && e.description == null) {
        return;
      }
      debugPrint('Google sign-in failed: ${e.code} ${e.description}');
      _showMessage(friendlyError(e));
    } catch (e) {
      if (!mounted) return;
      debugPrint('Google sign-in error: $e');
      _showMessage(friendlyError(e));
    } finally {
      if (mounted) setState(() => _googleLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.c.bg,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.all(24.0),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: (constraints.maxHeight - 48).clamp(0.0, double.infinity),
              ),
              child: Center(
                child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Login',
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.bold,
                  color: context.c.text,
                ),
              ),
              const SizedBox(height: 32),
              TextField(
                controller: _identifierController,
                keyboardType: TextInputType.phone,
                maxLength: 10,
                style: TextStyle(color: context.c.text),
                decoration: InputDecoration(
                  counterText: '',
                  labelText: 'Phone Number',
                  labelStyle: TextStyle(color: context.c.text),
                  enabledBorder: OutlineInputBorder(
                    borderSide: BorderSide(color: context.c.text),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderSide: const BorderSide(color: AppColors.brand, width: 2),
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _passwordController,
                obscureText: _obscurePassword,
                style: TextStyle(color: context.c.text),
                decoration: InputDecoration(
                  labelText: 'Password',
                  labelStyle: TextStyle(color: context.c.text),
                  enabledBorder: OutlineInputBorder(
                    borderSide: BorderSide(color: context.c.text),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderSide: const BorderSide(color: AppColors.brand, width: 2),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscurePassword ? Icons.visibility_off : Icons.visibility,
                      color: context.c.textSecondary,
                    ),
                    onPressed: () =>
                        setState(() => _obscurePassword = !_obscurePassword),
                  ),
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      fadeRoute(const UserForgotPasswordScreen()),
                    );
                  },
                  child: const Text(
                    'Forgot Password?',
                    style: TextStyle(color: AppColors.brand),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.brand,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: _loading ? null : _login,
                  child: _loading
                      ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Text('Login'),
                ),
              ),
              TextButton(
                onPressed: () {
                  Navigator.of(context).push(
                    fadeRoute(
                      OnboardingScreen(
                        accentColor: AppColors.brand,
                        nextScreenBuilder: (_) => const UserRegisterScreen(),
                      ),
                    ),
                  );
                },
                child: const Text(
                  'Create an account',
                  style: TextStyle(color: AppColors.brand),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: context.c.text,
                    side: BorderSide(color: context.c.faint),
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: _googleLoading ? null : _signInWithGoogle,
                  icon: _googleLoading
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: context.c.text,
                          ),
                        )
                      : const Icon(Icons.g_mobiledata, size: 24),
                  label: const Text('Sign in with Google'),
                ),
              ),
            ],
            ),
          ),
        ),
      ),
    ),
  ),
    );
  }
}
