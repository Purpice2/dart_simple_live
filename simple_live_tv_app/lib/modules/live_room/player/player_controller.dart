import 'dart:async';
import 'dart:io';

import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:simple_live_tv_app/app/controller/base_controller.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:simple_live_tv_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_tv_app/app/log.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

mixin PlayerMixin {
  GlobalKey<VideoState> globalPlayerKey = GlobalKey<VideoState>();
  GlobalKey globalDanmuKey = GlobalKey();

  /// 播放器实例
  late final player = Player(
    configuration: const PlayerConfiguration(
      title: "Simple Live Player",
      // bufferSize:
      //     // media-kit #549
      //     AppSettingsController.instance.playerBufferSize.value * 1024 * 1024,
    ),
  );

  /// 初始化播放器并设置 ao 参数
  Future<void> initializePlayer() async {
    var pp = player.platform as NativePlayer;

    // media_kit 仓库更新导致的问题，临时解决办法
    if (Platform.isAndroid) {
      await pp.setProperty('force-seekable', 'yes');
    }
  }

  /// 视频控制器
  late final videoController = VideoController(
    player,
    configuration: AppSettingsController.instance.playerCompatMode.value
        ? const VideoControllerConfiguration(
            vo: 'mediacodec_embed',
            hwdec: 'mediacodec',
          )
        : VideoControllerConfiguration(
            enableHardwareAcceleration:
                AppSettingsController.instance.hardwareDecode.value,
            androidAttachSurfaceAfterVideoParameters: false,
          ),
  );
}
mixin PlayerStateMixin on PlayerMixin {
  /// 是否显示弹幕
  RxBool showDanmakuState = false.obs;

  /// 是否显示控制器
  RxBool showControlsState = false.obs;

  /// 是否显示设置窗口
  RxBool showSettingState = false.obs;

  /// 是否显示弹幕设置窗口
  RxBool showDanmakuSettingState = false.obs;

  /// 是否处于锁定控制器状态
  RxBool lockControlsState = false.obs;

  /// 是否处于全屏状态
  RxBool fullScreenState = false.obs;

  /// 显示手势Tip
  RxBool showGestureTip = false.obs;

  /// 手势Tip文本
  RxString gestureTipText = "".obs;

  /// 显示提示底部Tip
  RxBool showBottomTip = false.obs;

  /// 提示底部Tip文本
  RxString bottomTipText = "".obs;

  /// 自动隐藏控制器计时器
  Timer? hideControlsTimer;

  /// 自动隐藏提示计时器
  Timer? hideSeekTipTimer;

  Widget? danmakuView;

  var showQualites = false.obs;
  var showLines = false.obs;

  /// 隐藏控制器
  void hideControls() {
    showControlsState.value = false;
    hideControlsTimer?.cancel();
  }

  void setLockState() {
    lockControlsState.value = !lockControlsState.value;
    if (lockControlsState.value) {
      showControlsState.value = false;
    } else {
      showControlsState.value = true;
    }
  }

  /// 显示控制器
  void showControls() {
    showControlsState.value = true;
    resetHideControlsTimer();
  }

  /// 开始隐藏控制器计时
  /// - 当点击控制器上时功能时需要重新计时
  void resetHideControlsTimer() {
    hideControlsTimer?.cancel();

    hideControlsTimer = Timer(
      const Duration(
        seconds: 5,
      ),
      hideControls,
    );
  }

  void updateScaleMode() {
    var boxFit = BoxFit.contain;
    double? aspectRatio;
    if (player.state.width != null && player.state.height != null) {
      aspectRatio = player.state.width! / player.state.height!;
    }

    if (AppSettingsController.instance.scaleMode.value == 0) {
      boxFit = BoxFit.contain;
    } else if (AppSettingsController.instance.scaleMode.value == 1) {
      boxFit = BoxFit.fill;
    } else if (AppSettingsController.instance.scaleMode.value == 2) {
      boxFit = BoxFit.cover;
    } else if (AppSettingsController.instance.scaleMode.value == 3) {
      boxFit = BoxFit.contain;
      aspectRatio = 16 / 9;
    } else if (AppSettingsController.instance.scaleMode.value == 4) {
      boxFit = BoxFit.contain;
      aspectRatio = 4 / 3;
    }
    globalPlayerKey.currentState?.update(
      aspectRatio: aspectRatio,
      fit: boxFit,
    );
  }
}
mixin PlayerDanmakuMixin on PlayerStateMixin {
  /// 弹幕控制器
  DanmakuController? danmakuController;

  void initDanmakuController(DanmakuController e) {
    danmakuController = e;
    // danmakuController?.updateOption(
    //   DanmakuOption(
    //     fontSize: AppSettingsController.instance.danmuSize.value.w,
    //     area: AppSettingsController.instance.danmuArea.value,
    //     duration: AppSettingsController.instance.danmuSpeed.value,
    //     opacity: AppSettingsController.instance.danmuOpacity.value,
    //     strokeWidth: AppSettingsController.instance.danmuStrokeWidth.value.w,
    //   ),
    // );
  }

  void updateDanmuOption(DanmakuOption? option) {
    if (danmakuController == null || option == null) return;
    danmakuController!.updateOption(option);
  }

  void disposeDanmakuController() {
    danmakuController?.clear();
  }

  void addDanmaku(List<DanmakuContentItem> items) {
    if (!showDanmakuState.value) {
      return;
    }
    for (var item in items) {
      danmakuController?.addDanmaku(item);
    }
  }
}
mixin PlayerSystemMixin on PlayerMixin, PlayerStateMixin, PlayerDanmakuMixin {
  final DeviceInfoPlugin deviceInfo = DeviceInfoPlugin();

  /// 初始化一些系统状态
  void initSystem() async {
    // 屏幕常亮
    WakelockPlus.enable();

    // 开始隐藏计时
    resetHideControlsTimer();
  }

  /// 释放一些系统状态
  Future resetSystem() async {
    await WakelockPlus.disable();
  }

  /// 是否是IOS16以下
  Future<bool> beforeIOS16() async {
    if (Platform.isIOS) {
      var info = await deviceInfo.iosInfo;
      var version = info.systemVersion;
      var versionInt = int.tryParse(version.split('.').first) ?? 0;
      return versionInt < 16;
    } else {
      return false;
    }
  }
}

class PlayerController extends BaseController
    with PlayerMixin, PlayerStateMixin, PlayerDanmakuMixin, PlayerSystemMixin {
  @override
  void onInit() {
    initSystem();
    initStream();
    super.onInit();
  }

  var width = 0.obs;
  var height = 0.obs;

  StreamSubscription<String>? _errorSubscription;
  StreamSubscription? _completedSubscription;
  StreamSubscription? _widthSubscription;
  StreamSubscription? _heightSubscription;
  StreamSubscription? _logSubscription;
  StreamSubscription? _bufferingSubscription;

  /// 卡缓冲看门狗：缓冲持续超过该时长则判定为卡死并自动恢复
  static const kBufferingTimeout = Duration(seconds: 15);

  /// 自动恢复后的宽限期，避免恢复动作本身引起的重新缓冲被再次判定
  static const kBufferingGrace = Duration(seconds: 20);

  /// 连续自动恢复的最大次数，超过后交由子类兜底（如切换线路）
  static const kBufferingMaxRecover = 3;

  Timer? _bufferingTimer;
  Timer? _bufferingGraceTimer;
  int _bufferingRecoverCount = 0;
  DateTime? _lastBufferingRecoverAt;

  /// 两次卡缓冲恢复间隔超过该时长，视为新的卡顿，重新累计次数
  static const kBufferingRecoverWindow = Duration(minutes: 2);

  void initStream() {
    _errorSubscription = player.stream.error.listen((event) {
      Log.d("播放器错误：$event");
      if (event.contains('no sound.')) {
        return;
      }
      //SmartDialog.showToast(event);
      mediaError(event);
    });

    _completedSubscription = player.stream.completed.listen((event) {
      if (event) {
        mediaEnd();
      }
    });
    _logSubscription = player.stream.log.listen((event) {
      Log.d("播放器日志：$event");
    });
    _widthSubscription = player.stream.width.listen((event) {
      Log.w(
          'width:$event  W:${(player.state.width)}  H:${(player.state.height)}');
      width.value = event ?? 0;
      // isVertical.value =
      //     (player.state.height ?? 9) > (player.state.width ?? 16);
    });
    _heightSubscription = player.stream.height.listen((event) {
      Log.w(
          'height:$event  W:${(player.state.width)}  H:${(player.state.height)}');
      height.value = event ?? 0;
      // isVertical.value =
      //     (player.state.height ?? 9) > (player.state.width ?? 16);
    });

    // 卡缓冲看门狗：media_kit 在缓冲卡死时既不发 error 也不发 completed，
    // 只能靠 buffering 流长时间为 true 来判断并自动恢复
    _bufferingSubscription = player.stream.buffering.listen((event) {
      if (event) {
        _startBufferingWatch();
      } else {
        _stopBufferingWatch();
      }
    });
  }

  void disposeStream() {
    _errorSubscription?.cancel();
    _completedSubscription?.cancel();
    _widthSubscription?.cancel();
    _heightSubscription?.cancel();
    _logSubscription?.cancel();
    _bufferingSubscription?.cancel();
    _bufferingTimer?.cancel();
    _bufferingTimer = null;
    _bufferingGraceTimer?.cancel();
    _bufferingGraceTimer = null;
  }

  /// 缓冲开始：启动卡死计时。恢复动作后的宽限期内不重复计时，
  /// 否则重开造成的重新缓冲会被立刻再次判定为卡死。
  void _startBufferingWatch() {
    if (_bufferingGraceTimer != null) {
      return;
    }
    if (_bufferingTimer != null) {
      return;
    }
    _bufferingTimer = Timer(kBufferingTimeout, () {
      _bufferingTimer = null;
      if (player.state.buffering != true) {
        return;
      }
      _onBufferingStuck();
    });
  }

  /// 缓冲结束：取消计时
  void _stopBufferingWatch() {
    _bufferingTimer?.cancel();
    _bufferingTimer = null;
  }

  /// 切换线路/重新加载时调用：清理全部看门狗状态
  void resetBufferingWatch() {
    _stopBufferingWatch();
    _bufferingGraceTimer?.cancel();
    _bufferingGraceTimer = null;
    _bufferingRecoverCount = 0;
    _lastBufferingRecoverAt = null;
  }

  /// 缓冲卡死：先原地恢复当前线路，多次失败后交给子类兜底
  void _onBufferingStuck() {
    // 距离上次恢复已过较长时间，说明之前的卡顿早已恢复，重新累计
    final now = DateTime.now();
    final last = _lastBufferingRecoverAt;
    if (last != null && now.difference(last) > kBufferingRecoverWindow) {
      _bufferingRecoverCount = 0;
    }
    _lastBufferingRecoverAt = now;
    _bufferingRecoverCount += 1;
    Log.w("播放卡缓冲超过${kBufferingTimeout.inSeconds}秒，"
        "第$_bufferingRecoverCount次自动恢复");
    if (_bufferingRecoverCount > kBufferingMaxRecover) {
      _bufferingRecoverCount = 0;
      bufferingStuck();
      return;
    }
    onBufferingRecover();
    // 恢复动作会重置看门狗，故宽限期必须在恢复之后设置
    _bufferingGraceTimer?.cancel();
    _bufferingGraceTimer = Timer(kBufferingGrace, () {
      _bufferingGraceTimer = null;
      // buffering 是状态流，宽限期内不会重复发事件；
      // 若到期仍处于缓冲，必须主动续上计时，否则会漏判
      if (player.state.buffering == true) {
        _startBufferingWatch();
      }
    });
  }

  /// 原地恢复播放，由子类覆写（默认恢复播放）
  void onBufferingRecover() {
    player.play();
  }

  /// 原地恢复多次仍无效时的兜底动作，由子类覆写（如切换线路）
  void bufferingStuck() {}

  void mediaEnd() {}

  void mediaError(String error) {}

  @override
  void onClose() async {
    Log.w("播放器关闭");
    disposeStream();
    disposeDanmakuController();
    await resetSystem();
    await player.dispose();
    super.onClose();
  }
}
