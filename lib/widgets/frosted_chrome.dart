import 'dart:ui' as ui show Image, ImageFilter, TileMode;

import 'package:flutter/material.dart';

/// 浮动磨砂 chrome（顶栏胶囊 + 输入胶囊）的唯一材质来源。
///
/// 两条「带」的架构保持不变：顶栏带（状态栏 + 浮动顶栏 + 渐隐）与输入栏带
/// （保留区 + 渐隐）。胶囊本身不跑模糊，只保留填充 / 发丝描边，坐在已经
/// 模糊的带上。因此滚到顶栏或输入栏下面的气泡文字由带统一打散，不会出现
/// 第三、第四个实时模糊。
///
/// 有场景照片时带不再跑 [BackdropFilter]：直接把预模糊、钉住的整窗壁纸
/// 裁成一条窗口（见 [FrostedChromeBand.frostedScene]），照片和滚动列表都
/// 不必每帧重新模糊。没有照片 / 首帧还没有模糊副本时才回落到 sigma 32 的
/// 实时 [ui.ImageFilter.blur]。
///
/// 实时滤镜保持 sigma 32，不对整条带做显式降采样：在 Impeller 上那会把
/// 气泡文字画成残影，落到状态栏 / 带上沿。
/// 填充、sigma、tileMode 与描边都放在这里，避免漂移。
/// 不引入任何第三方玻璃 / liquid-glass 库。
abstract final class FrostedChromeMaterial {
  const FrostedChromeMaterial._();

  /// 背景模糊半径：24–40 区间内取 32，足够打散底下的气泡文字。
  static const double blurSigma = 32;

  /// 模糊边缘采样方式。先用 Flutter 默认的 clamp；若带边缘出现硬边，
  /// 后续可只改这里为 [ui.TileMode.decal]，不影响其他材质参数。
  static const ui.TileMode backdropTileMode = ui.TileMode.clamp;

  /// 顶栏带和输入栏带共用的模糊滤镜：直接 sigma 32 模糊。
  /// 不做显式缩放 / 组合滤镜，避免把气泡文字画成残影。
  static final ui.ImageFilter _backdropFilter = _buildBackdropFilter();

  static ui.ImageFilter get backdropFilter => _backdropFilter;

  static ui.ImageFilter _buildBackdropFilter() {
    return ui.ImageFilter.blur(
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
  /// 旧的底部 scrim 只有 28dp，末条气泡贴在硬边上；48dp 足够把交界
  /// 揉进输入胶囊，又不会把最后一条消息的文字和 token 行一起淡掉。
  static const double bottomFadeLength = 48;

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

/// 顶栏 / 输入栏的模糊带：叠当前 scrim 渐变，再整体渐隐。带本身不拦截
/// 滚动 / 点击，胶囊仍然单独可点。
///
/// [frostedScene] 非空时带只是一个「窗口」：把已经预模糊、钉住的整窗壁纸
/// 按全屏 `BoxFit.cover` + `Alignment.center` 摆好，再裁出自己这一段。
/// 照片、壁纸裁切和键盘高度都不会让这段窗口重新取景；同一帧滚动时也
/// 不再对整条带跑 [BackdropFilter]。
///
/// 没有 [frostedScene]（首帧 / 用户图还没解码 / 纯 CSS）时，保留原来的
/// 实时 sigma 32 [BackdropFilter]，避免首帧和没有照片的主题变透明。
///
/// 带的外缘用 [ShaderMask] + [BlendMode.dstIn] 把「模糊 + 着色」当成一个
/// 整体做 alpha 渐隐：实心区保持完全不透明，[fade]（缺省 [fadeLength]）
/// 内一路淡到全透明，让磨砂霜面本身融进照片，而不是在 ClipRect 边缘
/// 留下一条硬模糊线。
class FrostedChromeBand extends StatelessWidget {
  const FrostedChromeBand({
    super.key,
    required this.height,
    required this.gradient,
    this.top,
    this.bottom,
    this.solidAtTop = true,
    this.fade,
    this.frostedScene,
    this.screenSize,
  });

  /// 实心区之后（[solidAtTop] 为 false 时是之前）的霜面渐隐长度（dp）。
  ///
  /// 旧 scrim 的 tint 只有 24 / 28dp，模糊却一直保持到 ClipRect 硬边，
  /// 所以照片上会出现一条硬横线。这里把模糊和着色一起拉到 96dp 渐隐；
  /// 这是默认 / 顶栏带长度，底部带可用 [fade] 传内容渐隐的 48dp。
  static const double fadeLength = 96;

  final double height;
  final Gradient gradient;
  final double? top;
  final double? bottom;

  /// true：带顶是实心霜面，往下渐隐（顶栏带）。
  /// false：带顶透明，往底部实心霜面渐隐（输入栏带）。
  final bool solidAtTop;

  /// 本条带的渐隐长度；null 时用 [fadeLength]（顶栏默认 96）。
  ///
  /// 底部带只盖输入栏保留区 + 短渐隐，不应继续用 96dp 的顶栏尾巴，
  /// 否则磨砂霜面仍会压住末条气泡的文字。
  final double? fade;

  /// 预模糊的整窗壁纸。非空时走「裁剪窗口」路径，不建 [BackdropFilter]。
  final ui.Image? frostedScene;

  /// 整窗逻辑尺寸（忽略 viewInsets）。模糊窗口按它铺满，带只负责裁剪。
  final Size? screenSize;

  /// 带在整窗坐标系里的顶边：底部带要把 keyboardInset 算进去。
  ///
  /// [screen] 必须始终是未被键盘缩小的整窗尺寸；[bottom] 只移动裁剪窗口，
  /// 不改变壁纸的取景。测试直接用它验证键盘不重裁壁纸。
  @visibleForTesting
  static double bandTopFor({
    required Size screen,
    required double height,
    double? top,
    double? bottom,
  }) {
    if (top != null) return top;
    if (bottom != null) return screen.height - bottom - height;
    return 0;
  }

  double _bandTopFor(Size screen) =>
      bandTopFor(screen: screen, height: height, top: top, bottom: bottom);

  /// 整窗壁纸窗口：全屏 RawImage 平移到带的坐标系，再由外层 ClipRect 裁切。
  Widget _buildSceneWindow(Size screen) {
    final bandTop = _bandTopFor(screen);
    return ClipRect(
      child: OverflowBox(
        alignment: Alignment.topLeft,
        minWidth: screen.width,
        maxWidth: screen.width,
        minHeight: screen.height,
        maxHeight: screen.height,
        child: Transform.translate(
          offset: Offset(0, -bandTop),
          child: RawImage(
            image: frostedScene,
            width: screen.width,
            height: screen.height,
            fit: BoxFit.cover,
            alignment: Alignment.center,
            filterQuality: FilterQuality.medium,
          ),
        ),
      ),
    );
  }

  /// 供 [ShaderMask] 使用的 alpha 渐变：实心区纯白（保留），外缘透明（擦除）。
  static LinearGradient maskGradient({
    required double height,
    required bool solidAtTop,
    double? fade,
  }) {
    final effectiveFade = fade ?? fadeLength;
    final fadeFraction = height <= 0
        ? 0.0
        : (effectiveFade / height).clamp(0.0, 1.0).toDouble();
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
    final scene = frostedScene;
    // 没显式传整窗尺寸时退回当前 MediaQuery；只要拿到场景图就走裁剪窗口。
    final screen = screenSize ?? MediaQuery.maybeOf(context)?.size;
    final useScene = scene != null && screen != null;
    final Widget material;
    if (useScene) {
      material = Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          _buildSceneWindow(screen),
          // tint 保持在模糊层之上，alpha 和没有照片时完全一致。
          DecoratedBox(
            decoration: BoxDecoration(gradient: gradient),
            child: const SizedBox.expand(),
          ),
        ],
      );
    } else {
      material = BackdropFilter(
        filter: FrostedChromeMaterial.backdropFilter,
        child: DecoratedBox(
          decoration: BoxDecoration(gradient: gradient),
          // DecoratedBox 无 child 时在部分引擎上会收成 0 高，渐隐等于没画。
          child: const SizedBox.expand(),
        ),
      );
    }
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
            fade: fade,
          ).createShader(bounds),
          child: ClipRect(child: material),
        ),
      ),
    );
  }
}
