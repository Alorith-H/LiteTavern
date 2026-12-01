import 'dart:ui' show ImageFilter, TileMode;

import 'package:flutter/material.dart';

/// 浮动磨砂 chrome（顶栏胶囊 + 输入胶囊）的唯一材质来源。
///
/// 两条「带」的架构保持不变：顶栏带（状态栏 + 浮动顶栏 + 渐隐）与输入栏带
/// （保留区 + 渐隐）各跑一次 [BackdropFilter]。胶囊本身不跑 BackdropFilter，
/// 只保留填充 / 发丝描边，坐在已经模糊的带上。因此滚到顶栏或输入栏下面的
/// 气泡文字由带统一打散，不会出现第三、第四个实时模糊。
///
/// 实时滤镜是 sigma 32 的 [ImageFilter.blur]；不再用 scale 0.25 的
/// compose 显式降采样——那在 Impeller 上会把气泡文字画成 1/4 大小的残影，
/// 落到状态栏 / 带上沿。降采样常量仅为测试保留，不参与实时滤镜。
/// 填充、sigma、tileMode 与描边都放在这里，避免漂移。
/// 不引入任何第三方玻璃 / liquid-glass 库。
abstract final class FrostedChromeMaterial {
  const FrostedChromeMaterial._();

  /// 背景模糊半径：24–40 区间内取 32，足够打散底下的气泡文字。
  static const double blurSigma = 32;

  /// 历史降采样比例：保留给测试断言，不再参与实时滤镜。
  static const double blurDownsample = 0.25;

  /// 历史降采样 sigma：8，保留给测试断言，不再参与实时滤镜。
  static const double backdropBlurSigma = blurSigma * blurDownsample;

  /// 模糊边缘采样方式。先用 Flutter 默认的 clamp；若带边缘出现硬边，
  /// 后续可只改这里为 [TileMode.decal]，不影响其他材质参数。
  static const TileMode backdropTileMode = TileMode.clamp;

  /// 顶栏带和输入栏带共用的模糊滤镜：直接 sigma 32 模糊。
  /// 不用 [ImageFilter.matrix] / [ImageFilter.compose]：显式的 0.25 缩放
  /// 曾让 1/4 大小的文字残影出现在状态栏 / 带上沿。
  static final ImageFilter _backdropFilter = _buildBackdropFilter();

  static ImageFilter get backdropFilter => _backdropFilter;

  static ImageFilter _buildBackdropFilter() {
    return ImageFilter.blur(
      sigmaX: blurSigma,
      sigmaY: blurSigma,
      tileMode: backdropTileMode,
    );
  }

  /// 浅色、没有场景照片时的霜面。低于 0.88，避免看起来像实心白卡片。
  static const Color lightFill = Color.fromRGBO(250, 249, 246, 0.72);

  /// 深色、没有场景照片时的霜面。
  static const Color darkFill = Color.fromRGBO(20, 18, 22, 0.66);

  /// 有场景 / 聊天背景照片时的霜面：深色倾向、让照片颜色透一点出来，
  /// 再靠 sigma 32 把底下气泡文字打散。浅色主题也走这一路，
  /// 否则 0.88 暖白会在深色图书馆上变成一块塑料白牌。
  static const Color sceneFill = Color.fromRGBO(22, 17, 15, 0.64);

  /// 发丝描边：比旧版略明显，给霜面留一圈边缘。
  static const Color lightHairline = Color.fromRGBO(0, 0, 0, 0.14);
  static const Color darkHairline = Color.fromRGBO(255, 255, 255, 0.18);

  static Color fill({required bool dark, bool scene = false}) {
    if (scene) return sceneFill;
    return dark ? darkFill : lightFill;
  }

  static Color hairline({required bool dark, bool scene = false}) {
    if (scene || dark) return darkHairline;
    return lightHairline;
  }

  static BoxDecoration decoration({
    required bool dark,
    required BorderRadius borderRadius,
    bool scene = false,
  }) {
    return BoxDecoration(
      color: fill(dark: dark, scene: scene),
      borderRadius: borderRadius,
      border: Border.all(
        color: hairline(dark: dark, scene: scene),
      ),
    );
  }
}

/// 共用磨砂玻璃面：把同一套材质套到任意圆角 child 上。
///
/// 顶栏的圆返回钮 / 胶囊标题 / 圆更多钮，以及输入栏胶囊都走这个 widget；
/// 只画填充和发丝描边，本身不跑 BackdropFilter——模糊由下面的
/// [FrostedChromeBand] 负责。只有 AR 打开时才使用，AR 关着仍用原来的
/// 不透明 AppBar / 胶囊。
class FrostedChrome extends StatelessWidget {
  const FrostedChrome({
    super.key,
    required this.borderRadius,
    required this.dark,
    required this.child,
    this.scene = false,
    this.padding,
    this.constraints,
  });

  final BorderRadius borderRadius;
  final bool dark;
  final bool scene;
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final BoxConstraints? constraints;

  @override
  Widget build(BuildContext context) {
    Widget content = child;
    if (padding != null || constraints != null) {
      content = Container(
        padding: padding,
        constraints: constraints,
        child: content,
      );
    }
    return ClipRRect(
      borderRadius: borderRadius,
      child: DecoratedBox(
        decoration: FrostedChromeMaterial.decoration(
          dark: dark,
          scene: scene,
          borderRadius: borderRadius,
        ),
        child: content,
      ),
    );
  }
}

/// 消息列表内容向浮动顶栏 / 输入栏渐隐的 alpha 遮罩。
///
/// 与 [FrostedChromeBand] 各管一件事：磨砂带只负责模糊和极浅着色，
/// 这里用 [BlendMode.dstIn] 直接下调列表像素的 alpha，让气泡文字在
/// chrome 边缘逐渐消失，而不是被顶栏 / 输入栏一刀切。
///
/// 只在 AR 开（磨砂 chrome）时套在列表上；AR 关仍是 v0.47 的不透明
/// AppBar + 胶囊，[wrap] 原样返回 child，不会产生 [ShaderMask]。
abstract final class FrostedContentFade {
  const FrostedContentFade._();

  /// 顶栏盒子底边往下、内容重新变实心的尾巴长度（dp）。
  /// 旧 scrim 只有 24dp，几乎看不出过渡；这里拉到 72dp。
  static const double topFadeLength = 72;

  /// 输入栏保留区上沿往上、内容开始变透明的尾巴长度（dp）。
  /// 旧 scrim 只有 28dp，末条气泡仍像硬矩形；这里拉到 96dp。
  static const double bottomFadeLength = 96;

  /// 给消息列表套渐隐遮罩。关闭时直接返回 child，不建 ShaderMask。
  static Widget wrap({
    required Widget child,
    required bool enabled,
    required double headerBottom,
    required double composerReserve,
  }) {
    if (!enabled) return child;
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) => maskGradient(
        bounds: bounds,
        headerBottom: headerBottom,
        composerReserve: composerReserve,
      ).createShader(bounds),
      child: child,
    );
  }

  /// 顶 / 底两段 alpha 渐变：顶部由透明过渡到实心，底部再由实心过渡到透明。
  ///
  /// 顶栏盒子（[headerBottom]）以上完全透明；往下 [topFadeLength] 内变实心。
  /// 输入栏保留区（body 底部往上 [composerReserve]）内完全透明；往上
  /// [bottomFadeLength] 内由实心渐隐。屏幕很矮时把中间实心区压到 0，
  /// 保证 stops 单调，不会出现倒序渐变。
  static LinearGradient maskGradient({
    required Rect bounds,
    required double headerBottom,
    required double composerReserve,
  }) {
    final height = bounds.height;
    double stopAt(double y) {
      if (height <= 0) return 0;
      return ((y - bounds.top) / height).clamp(0.0, 1.0).toDouble();
    }

    final topClearEnd = stopAt(headerBottom);
    var topOpaqueStart = stopAt(headerBottom + topFadeLength);
    if (topOpaqueStart < topClearEnd) topOpaqueStart = topClearEnd;

    final composerTop = bounds.bottom - composerReserve;
    var bottomOpaqueEnd = stopAt(composerTop - bottomFadeLength);
    if (bottomOpaqueEnd < topOpaqueStart) bottomOpaqueEnd = topOpaqueStart;
    var bottomClearStart = stopAt(composerTop);
    if (bottomClearStart < bottomOpaqueEnd) {
      bottomClearStart = bottomOpaqueEnd;
    }

    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: const [
        Color(0x00FFFFFF),
        Color(0x00FFFFFF),
        Color(0xFFFFFFFF),
        Color(0xFFFFFFFF),
        Color(0x00FFFFFF),
        Color(0x00FFFFFF),
      ],
      stops: [
        0,
        topClearEnd,
        topOpaqueStart,
        bottomOpaqueEnd,
        bottomClearStart,
        1,
      ],
    );
  }
}

/// 顶栏 / 输入栏的模糊带：整块 rect 只跑一个降采样 [BackdropFilter]，
/// 再叠当前 scrim 渐变。带本身不拦截滚动 / 点击，胶囊仍然单独可点。
///
/// 带的外缘用 [ShaderMask] + [BlendMode.dstIn] 把「模糊 + 着色」当成一个
/// 整体做 alpha 渐隐：实心区保持完全不透明，[fadeLength] 内一路淡到全透明，
/// 让磨砂霜面本身融进照片，而不是在 ClipRect 边缘留下一条硬模糊线。
class FrostedChromeBand extends StatelessWidget {
  const FrostedChromeBand({
    super.key,
    required this.height,
    required this.gradient,
    this.top,
    this.bottom,
    this.solidAtTop = true,
  });

  /// 实心区之后（[solidAtTop] 为 false 时是之前）的霜面渐隐长度（dp）。
  ///
  /// 旧 scrim 的 tint 只有 24 / 28dp，模糊却一直保持到 ClipRect 硬边，
  /// 所以照片上会出现一条硬横线。这里把模糊和着色一起拉到 96dp 渐隐。
  static const double fadeLength = 96;

  final double height;
  final Gradient gradient;
  final double? top;
  final double? bottom;

  /// true：带顶是实心霜面，往下渐隐（顶栏带）。
  /// false：带顶透明，往底部实心霜面渐隐（输入栏带）。
  final bool solidAtTop;

  /// 供 [ShaderMask] 使用的 alpha 渐变：实心区纯白（保留），外缘透明（擦除）。
  static LinearGradient maskGradient({
    required double height,
    required bool solidAtTop,
  }) {
    final fadeFraction = height <= 0
        ? 0.0
        : (fadeLength / height).clamp(0.0, 1.0).toDouble();
    final solidFraction = 1.0 - fadeFraction;
    if (solidAtTop) {
      return LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: const [Color(0xFFFFFFFF), Color(0xFFFFFFFF), Color(0x00FFFFFF)],
        stops: [0, solidFraction, 1],
      );
    }
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: const [Color(0x00FFFFFF), Color(0xFFFFFFFF), Color(0xFFFFFFFF)],
      stops: [0, fadeFraction, 1],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: top,
      left: 0,
      right: 0,
      bottom: bottom,
      height: height,
      child: IgnorePointer(
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) => maskGradient(
            height: height,
            solidAtTop: solidAtTop,
          ).createShader(bounds),
          child: ClipRect(
            child: BackdropFilter(
              filter: FrostedChromeMaterial.backdropFilter,
              child: DecoratedBox(
                decoration: BoxDecoration(gradient: gradient),
                // DecoratedBox 无 child 时在部分引擎上会收成 0 高，渐隐等于没画。
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
