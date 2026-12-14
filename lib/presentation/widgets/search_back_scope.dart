import 'package:flutter/material.dart';

/// Back while a page's search has text clears it and stays on the page (its
/// home, or its whole list), on every platform: Android's back, the iPhone's
/// edge swipe, Esc and the mouse's back button all ask the page first
/// (MainLayout's back goes through maybePop). A second Back leaves the page.
///
/// Wrap the page's search field: the check belongs to the page's route
/// wherever it sits in the page.
class SearchBackScope extends StatelessWidget {
  const SearchBackScope({
    super.key,
    required this.active,
    required this.onClear,
    required this.child,
  });

  /// The search has text (or results are showing).
  final bool active;

  /// Empties the field and whatever the page keeps of the search.
  final VoidCallback onClear;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !active,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        FocusManager.instance.primaryFocus?.unfocus();
        onClear();
      },
      child: child,
    );
  }
}
