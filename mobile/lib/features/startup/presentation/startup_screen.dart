import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

class StartupScreen extends StatelessWidget {
  const StartupScreen({required this.onFinished, super.key});
  final VoidCallback onFinished;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xFFFFFBF1),
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0.0, end: 1.0),
        duration: const Duration(milliseconds: 500),
        onEnd: onFinished,
        builder: (_, value, child) => Opacity(
          opacity:
              1 -
              Curves.easeIn.transform(((value - .72) / .28).clamp(0.0, 1.0)),
          child: child,
        ),
        child: Scaffold(
          body: AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle.dark.copyWith(
              systemNavigationBarColor: const Color(0x00000000),
              systemNavigationBarIconBrightness: Brightness.light,
            ),
            child: ColoredBox(
              color: const Color(0xFFFFFBF1),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  const brand = Expanded(
                    child: SafeArea(
                      minimum: EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 8,
                      ),
                      child: Center(child: _Brand()),
                    ),
                  );
                  final landscape =
                      constraints.maxWidth > constraints.maxHeight;
                  final fields = Image.asset(
                    'assets/fields.png',
                    width: double.infinity,
                    fit: landscape ? BoxFit.contain : BoxFit.cover,
                    alignment: Alignment.bottomCenter,
                    excludeFromSemantics: true,
                  );
                  final scene = ShaderMask(
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (bounds) => LinearGradient(
                      begin: landscape
                          ? Alignment.centerLeft
                          : Alignment.topCenter,
                      end: landscape
                          ? Alignment.centerRight
                          : Alignment.bottomCenter,
                      colors: const [Color(0x00000000), Color(0xFF000000)],
                      stops: const [0, 0.20],
                    ).createShader(bounds),
                    child: fields,
                  );
                  if (landscape) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        brand,
                        Expanded(child: scene),
                      ],
                    );
                  }
                  // 按插画比例预留首帧空间，避免图片解码后文字移位。
                  final sceneHeight = (constraints.maxWidth * 360 / 440).clamp(
                    0.0,
                    constraints.maxHeight * 0.41,
                  );
                  return Column(
                    children: [
                      brand,
                      SizedBox(height: sceneHeight, child: scene),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Brand extends StatelessWidget {
  const _Brand();

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).height < 600;
    return LayoutBuilder(
      builder: (_, bounds) => FittedBox(
        fit: BoxFit.scaleDown,
        child: SizedBox(
          width: bounds.maxWidth,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Image.asset(
                'assets/sprout.png',
                width: compact ? 62 : 86,
                height: compact ? 62 : 86,
                excludeFromSemantics: true,
              ),
              SizedBox(height: compact ? 8 : 16),
              Semantics(
                header: true,
                child: const Text(
                  '秧秧',
                  style: TextStyle(
                    color: Color(0xFF20543E),
                    fontSize: 44,
                    fontWeight: FontWeight.w700,
                    height: 1.25,
                    letterSpacing: 5,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
