# kd_ui

Design tokens, light and dark themes and shared widgets for KubeDesk
applications. The widgets have no desktop-specific layout; the phone screen
frames are listed at the end.

- `KdTokens`: colours, spacing, radii and motion values; read with `context.kd`.
- `KdTheme.light()` / `KdTheme.dark()`: Material themes built from the tokens.
- Widgets: `KdCard`, `KdBanner`, `KdDialog`, `KdSegmented`, `KdSettingRow`,
  `KdStatusPill`, `KdIconButton`, `KdCopyButton`, `KdProgressBar`,
  `KdEmptyState` and a few more in `lib/src/widgets.dart`.
- Phone layouts (`lib/src/mobile_widgets.dart`): `KdPage` (screen frame with a
  top bar), `KdListGroup` and `KdNavRow` (grouped list rows of at least 44
  points), `showKdSheet` / `KdSheetBody` (modal bottom sheet) and
  `kdMinTouchTarget`.
- `ParticipantPalette`: the eight colours that tell the people of a shared session
  apart, with the slate of the person at the controlled computer. The desktop and
  phone apps read them from here.
