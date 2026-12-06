import 'package:flutter/material.dart';

import 'theme.dart';

/// The bar at the top of the app when the site has a newer build than the one
/// this page was loaded with. One tap reloads into the newest build.
class UpdateBar extends StatelessWidget {
  const UpdateBar({super.key, required this.text, required this.onTap});

  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.primary,
      child: SafeArea(
        bottom: false,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Icon(Icons.system_update_alt, size: 18, color: scheme.onPrimary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(text, style: TextStyle(color: scheme.onPrimary, fontWeight: FontWeight.w600)),
                ),
                Icon(Icons.refresh, size: 18, color: scheme.onPrimary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Full screen for a build the site no longer accepts. Nothing else is
/// reachable until the person updates, so a stale client cannot send plain
/// text into an encrypted conversation.
class UpdateBlocked extends StatelessWidget {
  const UpdateBlocked({
    super.key,
    required this.title,
    required this.body,
    required this.action,
    required this.onTap,
    this.icon = Icons.system_update,
  });

  final String title;
  final String body;
  final String action;
  final VoidCallback onTap;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // A foreground on the surface takes the emphasis token: primary
                // is a fill colour and measures 1.64:1 on the dark background.
                Icon(icon, size: 48, color: LamTokens.of(context).emphasis),
                const SizedBox(height: 16),
                Text(title, style: Theme.of(context).textTheme.titleLarge, textAlign: TextAlign.center),
                const SizedBox(height: 8),
                Text(
                  body,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: scheme.onSurface),
                ),
                const SizedBox(height: 24),
                FilledButton(onPressed: onTap, child: Text(action)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
