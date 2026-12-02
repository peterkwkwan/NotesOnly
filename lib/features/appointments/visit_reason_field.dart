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
InputDecoration desktopVisitReasonDecoration(PelviColors c) {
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
