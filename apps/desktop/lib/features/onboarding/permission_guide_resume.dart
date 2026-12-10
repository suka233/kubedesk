import 'dart:async';

import 'package:flutter/widgets.dart';

import 'mac_permission_guide.dart';
import 'permission_guide.dart';

/// Reopens a permission dialog after the main view's navigator is ready.
class PermissionGuideResumeRoute extends StatefulWidget {
  const PermissionGuideResumeRoute({super.key, required this.child});

  final Widget child;

  @override
  State<PermissionGuideResumeRoute> createState() => _PermissionGuideResumeRouteState();
}

class _PermissionGuideResumeRouteState extends State<PermissionGuideResumeRoute> {
  @override
  void initState() {
    super.initState();
    final restoredPage = MacPermissionGuide.instance.restoredPage;
    final resume = restoredPage.value;
    if (resume == null || resume.page == PermissionGuidePage.onboarding) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      restoredPage.value = null;
      unawaited(showPermissionGuideDialog(context, forService: resume.page.isAgent));
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
