import 'package:flutter/material.dart';

import '../../theme/theme.dart';

const visitReasonPresets = ['Physio-MSK', 'Physio-WH'];

/// Optional visit reason. Pick a preset or type anything else. Empty is allowed.
class VisitReasonField extends StatefulWidget {
  const VisitReasonField({
    super.key,
    required this.controller,
    this.enabled = true,
    this.style,
    this.decoration,
  });

  final TextEditingController controller;
  final bool enabled;
  final TextStyle? style;
  final InputDecoration? decoration;

  @override
  State<VisitReasonField> createState() => _VisitReasonFieldState();
}

class _VisitReasonFieldState extends State<VisitReasonField> {
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RawAutocomplete<String>(
      textEditingController: widget.controller,
      focusNode: _focus,
      optionsBuilder: (value) {
        if (!widget.enabled) return const Iterable<String>.empty();
        final q = value.text.trim().toLowerCase();
        if (q.isEmpty) return visitReasonPresets;
        return visitReasonPresets.where((p) => p.toLowerCase().contains(q));
      },
      optionsViewBuilder: _visitReasonOptions,
      fieldViewBuilder: (context, controller, focusNode, onSubmitted) {
        return TextField(
          controller: controller,
          focusNode: focusNode,
          enabled: widget.enabled,
          style: widget.style,
          decoration: widget.decoration,
          onSubmitted: (_) => onSubmitted(),
        );
      },
    );
  }
}

/// Same border treatment as the desktop appointment-notes field.
InputDecoration desktopVisitReasonDecoration(PelviPalette c) {
  return InputDecoration(
    hintText: 'Physio-MSK, Physio-WH, or custom',
    hintStyle: TextStyle(fontSize: 13, color: c.inkMuted),
    filled: true,
    fillColor: c.surface,
    contentPadding: const EdgeInsets.all(12),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(PelviRadius.sm),
      borderSide: BorderSide(color: c.border),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(PelviRadius.sm),
      borderSide: BorderSide(color: c.border),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(PelviRadius.sm),
      borderSide: BorderSide(color: c.pink700),
    ),
    disabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(PelviRadius.sm),
      borderSide: BorderSide(color: c.border),
    ),
  );
}

Widget _visitReasonOptions(
  BuildContext context,
  AutocompleteOnSelected<String> onSelected,
  Iterable<String> options,
) {
  final c = PelviColors.of(context);
  return Align(
    alignment: Alignment.topLeft,
    child: Material(
      color: c.surface,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: c.border),
        borderRadius: BorderRadius.circular(PelviRadius.sm),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 200),
        child: ListView.builder(
          padding: EdgeInsets.zero,
          shrinkWrap: true,
          itemCount: options.length,
          itemBuilder: (context, index) {
            final option = options.elementAt(index);
            final highlight =
                AutocompleteHighlightedOption.of(context) == index;
            return InkWell(
              onTap: () => onSelected(option),
              child: Container(
                color: highlight ? c.pink50 : c.surface,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Text(
                  option,
                  style: TextStyle(fontSize: 13, color: c.ink),
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
}
