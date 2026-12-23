// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'package:material_ui/material_ui.dart';

import '../domain/page_display.dart';
import 'strings.dart';

typedef PageDisplay = ({
  PageSpread spread,
  bool darkPages,
  bool highlightLinks,
});

class PageDisplayDialog extends StatefulWidget {
  const PageDisplayDialog({
    required this.initial,
    required this.strings,
    super.key,
  });
  final PageDisplay initial;
  final PaperStrings strings;
  @override
  State<PageDisplayDialog> createState() => _PageDisplayDialogState();
}

class _PageDisplayDialogState extends State<PageDisplayDialog> {
  late PageSpread spread = widget.initial.spread;
  late bool darkPages = widget.initial.darkPages;
  late bool highlightLinks = widget.initial.highlightLinks;

  @override
  Widget build(BuildContext context) {
    final s = widget.strings;
    return AlertDialog(
      scrollable: true,
      title: Text(s['pageDisplay']),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            RadioGroup<PageSpread>(
              groupValue: spread,
              onChanged: (value) {
                if (value != null) setState(() => spread = value);
              },
              child: Column(
                children: [
                  for (final (value, label) in [
                    (PageSpread.single, 'pageSpreadSingle'),
                    (PageSpread.facing, 'pageSpreadFacing'),
                    (PageSpread.facingRightToLeft, 'pageSpreadFacingRtl'),
                  ])
                    RadioListTile(value: value, title: Text(s[label])),
                ],
              ),
            ),
            const Divider(),
            SwitchListTile(
              value: darkPages,
              onChanged: (value) => setState(() => darkPages = value),
              title: Text(s['darkPages']),
              subtitle: Text(s['darkPagesHint']),
            ),
            SwitchListTile(
              value: highlightLinks,
              onChanged: (value) => setState(() => highlightLinks = value),
              title: Text(s['highlightLinks']),
              subtitle: Text(s['highlightLinksHint']),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s['cancel']),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, (
            spread: spread,
            darkPages: darkPages,
            highlightLinks: highlightLinks,
          )),
          child: Text(s['save']),
        ),
      ],
    );
  }
}
