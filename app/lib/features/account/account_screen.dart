import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/config.dart';
import '../../core/links.dart';
import '../../core/models.dart';
import '../../core/theme.dart';
import '../../data/providers.dart';
import '../home/catalog.dart';

/// Account details and settings: email confirmation, password, privacy
/// policy, logging out and deleting the account.
class AccountScreen extends ConsumerStatefulWidget {
  const AccountScreen({super.key});

  @override
  ConsumerState<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends ConsumerState<AccountScreen> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // Pick up an email confirmed since the last login.
    Future.microtask(() => ref.read(authProvider.notifier).refreshUser().catchError((_) {}));
  }

  void _snack(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _run(Future<void> Function() action, {String? done}) async {
    setState(() => _busy = true);
    try {
      await action();
      if (done != null && mounted) _snack(done);
    } catch (e) {
      if (mounted) _snack('$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _changePassword() async {
    final changed = await showDialog<bool>(context: context, builder: (_) => const _ChangePasswordDialog());
    if (changed == true && mounted) _snack('Password changed. Other devices have been logged out.');
  }

  Future<void> _deleteAccount() async {
    final deleted = await showDialog<bool>(context: context, builder: (_) => const _DeleteAccountDialog());
    if (deleted != true || !mounted) return;
    ref.invalidate(catalogProvider);
    _snack('Your account has been deleted.');
    context.go('/');
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authProvider).user;
    if (user == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Account')),
        body: Center(
          child: FilledButton(onPressed: () => context.go('/login'), child: const Text('Log in')),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Account')),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 16),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(user.displayName, style: Fonts.display(size: 28)),
                    const SizedBox(height: 4),
                    Text(user.email, style: Fonts.sans(size: 15, color: Palette.muted)),
                  ]),
                ),
                _EmailStatus(user: user, busy: _busy, run: _run),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.lock_outline),
                  title: const Text('Change password'),
                  onTap: _busy ? null : _changePassword,
                ),
                ListTile(
                  leading: const Icon(Icons.privacy_tip_outlined),
                  title: const Text('Privacy policy'),
                  trailing: const Icon(Icons.open_in_new, size: 18),
                  onTap: () => openLink(context, AppConfig.privacyPolicyUrl),
                ),
                ListTile(
                  leading: const Icon(Icons.logout),
                  title: const Text('Log out'),
                  onTap: _busy
                      ? null
                      : () {
                          final router = GoRouter.of(context);
                          _run(() async {
                            await ref.read(authProvider.notifier).logout();
                            router.go('/');
                          });
                        },
                ),
                const Divider(),
                if (user.isAdmin)
                  const ListTile(
                    leading: Icon(Icons.delete_forever_outlined),
                    title: Text('Delete account'),
                    subtitle: Text('Admin accounts are managed in the server configuration (ADMIN_EMAIL).'),
                    enabled: false,
                  )
                else
                  ListTile(
                    leading: const Icon(Icons.delete_forever_outlined, color: Palette.incorrect),
                    title: Text('Delete account', style: Fonts.sans(size: 16, color: Palette.incorrect)),
                    subtitle: const Text('Permanently deletes your account, progress and streak.'),
                    onTap: _busy ? null : _deleteAccount,
                  ),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmailStatus extends ConsumerWidget {
  const _EmailStatus({required this.user, required this.busy, required this.run});

  final User user;
  final bool busy;
  final Future<void> Function(Future<void> Function(), {String? done}) run;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (user.emailVerified) {
      return const ListTile(
        leading: Icon(Icons.verified_outlined, color: Palette.success),
        title: Text('Email confirmed'),
      );
    }
    return ListTile(
      leading: const Icon(Icons.mark_email_unread_outlined, color: Palette.accent),
      title: const Text('Email not confirmed'),
      subtitle: const Text('Open the link we emailed you. You need a confirmed email to recover a lost password.'),
      isThreeLine: true,
      trailing: Wrap(spacing: 4, children: [
        TextButton(
          onPressed: busy
              ? null
              : () => run(() => ref.read(apiClientProvider).resendVerification(), done: 'Confirmation email sent.'),
          child: const Text('Resend'),
        ),
        IconButton(
          tooltip: 'Check again',
          onPressed: busy ? null : () => run(() => ref.read(authProvider.notifier).refreshUser()),
          icon: const Icon(Icons.refresh),
        ),
      ]),
    );
  }
}

class _ChangePasswordDialog extends ConsumerStatefulWidget {
  const _ChangePasswordDialog();

  @override
  ConsumerState<_ChangePasswordDialog> createState() => _ChangePasswordDialogState();
}

class _ChangePasswordDialogState extends ConsumerState<_ChangePasswordDialog> {
  final _form = GlobalKey<FormState>();
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _repeat = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _repeat.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(authProvider.notifier).changePassword(_current.text, _next.text);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Change password'),
      content: SizedBox(
        width: 400,
        child: Form(
          key: _form,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextFormField(
              controller: _current,
              obscureText: true,
              autofillHints: const [AutofillHints.password],
              decoration: const InputDecoration(labelText: 'Current password'),
              validator: (v) => (v ?? '').isEmpty ? 'Enter your current password' : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _next,
              obscureText: true,
              autofillHints: const [AutofillHints.newPassword],
              decoration: const InputDecoration(labelText: 'New password'),
              validator: (v) => (v ?? '').length >= 8 ? null : 'At least 8 characters',
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _repeat,
              obscureText: true,
              autofillHints: const [AutofillHints.newPassword],
              decoration: const InputDecoration(labelText: 'Repeat new password'),
              validator: (v) => v == _next.text ? null : 'The passwords don\'t match',
              onFieldSubmitted: (_) => _submit(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: Fonts.sans(size: 13, color: Palette.incorrect)),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _submit, child: const Text('Change password')),
      ],
    );
  }
}

class _DeleteAccountDialog extends ConsumerStatefulWidget {
  const _DeleteAccountDialog();

  @override
  ConsumerState<_DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends ConsumerState<_DeleteAccountDialog> {
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_password.text.isEmpty) {
      setState(() => _error = 'Enter your password to confirm.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(authProvider.notifier).deleteAccount(_password.text);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Delete your account?'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text(
            'This permanently deletes your account, your progress, streak and statistics on every device. '
            'It can\'t be undone.',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _password,
            obscureText: true,
            autofocus: true,
            autofillHints: const [AutofillHints.password],
            decoration: const InputDecoration(labelText: 'Password'),
            onSubmitted: (_) => _submit(),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: Fonts.sans(size: 13, color: Palette.incorrect)),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: Palette.incorrect),
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Delete account'),
        ),
      ],
    );
  }
}
