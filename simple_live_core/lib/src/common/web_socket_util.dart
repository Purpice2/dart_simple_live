import 'dart:async';

import 'package:web_socket_channel/io.dart';

enum SocketStatus {
  connected,
  failed,
  closed,
}

class WebScoketUtils {
  SocketStatus status = SocketStatus.closed;

  /// 链接
  final String url;

  /// 备用链接
  final String? backupUrl;

  /// 心跳时间
  final int heartBeatTime;

  /// 接收到信息
  final Function(dynamic)? onMessage;

  /// 连接关闭
  final Function(String msg)? onClose;

  /// 尝试重连
  final Function()? onReconnect;

  /// 准备就绪
  final Function()? onReady;

  /// 心跳
  final Function()? onHeartBeat;

  /// 请求头
  Map<String, dynamic>? headers;
  WebScoketUtils({
    required this.url,
    required this.heartBeatTime,
    this.onMessage,
    this.onClose,
    this.onReconnect,
    this.onReady,
    this.onHeartBeat,
    this.headers,
    this.backupUrl,
  });
  IOWebSocketChannel? webSocket;
  Timer? heartBeatTimer;

  /// 重连次数
  int reconnectTime = 0;
  Timer? reconnectTimer;

  /// 最大重连次数
  int maxReconnectTime = 5;

  StreamSubscription<dynamic>? streamSubscription;

  /// 是否处于"期望连接"状态，close() 后为 false，用于丢弃过期的异步回调
  bool _active = false;

  /// 连接代次，每次 connect()/close() 递增，用于丢弃过期的握手结果
  int _generation = 0;

  /// 是否正在握手，避免重连定时器与进行中的握手重复调度
  bool _connecting = false;

  /// 判断回调是否仍属于当前有效的连接
  bool _isCurrent(int generation) => _active && generation == _generation;

  void connect({bool retry = false}) {
    _active = true;
    _connecting = false;
    reconnectTime = 0;
    _generation++;
    // 只清理传输层与定时器，不修改 _active，避免取消进行中的重连调度
    _cancelTimers();
    _disposeTransport();
    status = SocketStatus.closed;
    unawaited(_connectGeneration(_generation, startWithBackup: retry));
  }

  /// 建立指定代次的连接，先主地址后备用地址
  Future<void> _connectGeneration(
    int generation, {
    bool startWithBackup = false,
  }) async {
    if (!_isCurrent(generation)) {
      return;
    }
    _connecting = true;

    var candidates = <String>[url];
    if (backupUrl != null && backupUrl!.isNotEmpty) {
      if (startWithBackup) {
        candidates.insert(0, backupUrl!);
      } else {
        candidates.add(backupUrl!);
      }
    }

    Object? lastError;
    for (var wsurl in candidates) {
      if (!_isCurrent(generation)) {
        _connecting = false;
        return;
      }
      IOWebSocketChannel? channel;
      try {
        channel = IOWebSocketChannel.connect(
          wsurl,
          connectTimeout: const Duration(seconds: 10),
          headers: headers,
        );
        await channel.ready;
        // 握手期间可能已被 close() 或新的 connect() 取代
        if (!_isCurrent(generation)) {
          _discardCandidate(channel);
          _connecting = false;
          return;
        }
        webSocket = channel;
        _connecting = false;
        ready();
        return;
      } catch (e) {
        lastError = e;
        _discardCandidate(channel);
      }
    }

    _connecting = false;
    if (!_isCurrent(generation)) {
      return;
    }
    // 握手失败也要进入统一的重连流程，且累加重连次数
    _handleFailure(lastError ?? StateError("WebSocket 连接失败"), generation);
  }

  /// 丢弃握手失败或已过期的连接，先消费 stream 再关闭，避免 sink.close 挂起
  void _discardCandidate(IOWebSocketChannel? channel) {
    if (channel == null) {
      return;
    }
    try {
      channel.stream.listen((_) {}, onError: (Object e, StackTrace s) {}).cancel();
    } catch (_) {}
    channel.sink.close().then((_) {}, onError: (Object e) {});
  }

  /// 连接完成
  void ready() {
    status = SocketStatus.connected;

    streamSubscription = webSocket?.stream.listen(
      (data) => receiveMessage(data),
      onError: (e, s) => onError(e, s),
      onDone: onDone,
      cancelOnError: true,
    );

    onReady?.call();
    initHeartBeat();
  }

  void initHeartBeat() {
    heartBeatTimer?.cancel();
    heartBeatTimer = Timer.periodic(
      Duration(milliseconds: heartBeatTime),
      (timer) {
        onHeartBeat?.call();
      },
    );
  }

  void receiveMessage(dynamic data) {
    //接受到一条信息才算重连成功
    reconnectTime = 0;
    onMessage?.call(data);
  }

  void onError(e, s) {
    _handleFailure(e is Object ? e : StateError("$e"));
  }

  void onDone() {
    _handleFailure(StateError("WebSocket 连接已断开"));
  }

  /// 统一的失败处理：握手失败、流错误、远端关闭都走这里
  void _handleFailure(Object error, [int? generation]) {
    if (generation != null && !_isCurrent(generation)) {
      return;
    }
    if (!_active) {
      return;
    }
    status = SocketStatus.failed;
    onClose?.call(error.toString());
    _disposeTransport();
    _scheduleReconnect();
  }

  /// 调度一次重连，超过最大次数后彻底关闭
  void _scheduleReconnect() {
    if (!_active || reconnectTimer != null || _connecting) {
      return;
    }
    if (reconnectTime >= maxReconnectTime) {
      onClose?.call("重连超过最大次数，与服务器断开连接");
      _active = false;
      _generation++;
      status = SocketStatus.closed;
      _cancelTimers();
      _disposeTransport();
      return;
    }
    reconnectTime++;
    // 单次定时器，失败后由 _handleFailure 再次调度，避免周期任务反复触发
    reconnectTimer = Timer(const Duration(seconds: 5), () {
      reconnectTimer = null;
      if (!_active) {
        return;
      }
      onReconnect?.call();
      unawaited(_connectGeneration(_generation));
    });
  }

  void sendMessage(dynamic message) {
    if (status == SocketStatus.connected) {
      webSocket?.sink.add(message);
    }
  }

  void close() {
    _active = false;
    _connecting = false;
    _generation++;
    status = SocketStatus.closed;
    _cancelTimers();
    _disposeTransport();
  }

  void _cancelTimers() {
    reconnectTimer?.cancel();
    reconnectTimer = null;

    heartBeatTimer?.cancel();
    heartBeatTimer = null;
  }

  void _disposeTransport() {
    streamSubscription?.cancel();
    streamSubscription = null;

    var socket = webSocket;
    webSocket = null;
    socket?.sink.close().then((_) {}, onError: (Object e) {});
  }

  /// 兼容旧调用：按一次断线处理
  void reconnect() {
    if (!_active) {
      return;
    }
    status = SocketStatus.closed;
    _scheduleReconnect();
  }
}
