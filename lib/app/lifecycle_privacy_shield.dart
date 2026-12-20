import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

class LifecyclePrivacyShield extends StatefulWidget {
  const LifecyclePrivacyShield({
    required this.child,
    required this.onConceal,
    required this.onResume,
    required this.onMemoryPressure,
    super.key,
  });

  final Widget child;
  final VoidCallback onConceal;
  final Future<void> Function() onResume;
  final VoidCallback onMemoryPressure;

  @override
  State<LifecyclePrivacyShield> createState() => _LifecyclePrivacyShieldState();
}

class _LifecyclePrivacyShieldState extends State<LifecyclePrivacyShield>
    with WidgetsBindingObserver {
  late bool _concealed;

  @override
  void initState() {
    super.initState();
    final state = WidgetsBinding.instance.lifecycleState;
    _concealed = state != null && state != AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_concealed && mounted) setState(() => _concealed = false);
      unawaited(widget.onResume());
      return;
    }
    if (!_concealed) {
      widget.onConceal();
      if (mounted) setState(() => _concealed = true);
    }
  }

  @override
  void didHaveMemoryPressure() => widget.onMemoryPressure();

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    alignment: Alignment.topLeft,
    children: [
      ExcludeSemantics(
        excluding: _concealed,
        child: IgnorePointer(ignoring: _concealed, child: widget.child),
      ),
      if (_concealed)
        Positioned.fill(
          child: ExcludeSemantics(
            child: ClipRect(
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 32, sigmaY: 32),
                child: const ColoredBox(
                  key: ValueKey('lifecycle-privacy-shield'),
                  color: Color(0x59FAFAF8),
                ),
              ),
            ),
          ),
        ),
    ],
  );
}
