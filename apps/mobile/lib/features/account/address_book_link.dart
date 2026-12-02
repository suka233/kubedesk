import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/routes.dart';

/// The small button in the header of "My devices" that opens the address books.
/// It works signed out too: the page then asks to sign in.
class AddressBookLink extends StatelessWidget {
  const AddressBookLink({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return TextButton.icon(
      key: const ValueKey('address-book-link'),
      style: TextButton.styleFrom(
        minimumSize: const Size(0, kdMinTouchTarget),
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12),
        foregroundColor: t.accent,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: () => AppRoutes.openAddressBook(context),
      icon: const Icon(Icons.collections_bookmark_outlined, size: 18),
      label: Text(l.addressBookTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }
}
