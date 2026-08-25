/// A Flutter package which simplifies flows with a flexible, declarative API.
library flow_builder;

import 'dart:collection';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Signature for function which generates a [List<Page>] given an input of [T]
/// and the current [List<Page>].
typedef OnGeneratePages<T> = List<Page<dynamic>> Function(
  T state,
  List<Page<dynamic>> pages,
);

/// Signature for function which given an input flow state [T] will
/// output a new flow state [T].
///
/// It is used to compute the next flow state with [FlowController.update] and
/// [FlowController.complete].
typedef FlowCallback<T> = T Function(T state);

/// Signature for function which given a [RouteInformation] (e.g. a deep
/// link) and the current flow state [T] returns an updated flow state [T].
///
/// Used by [FlowBuilder.onLocationChanged] to derive flow state from the
/// app's current location, both at cold start (the platform's default
/// route) and at runtime (a system `pushRouteInformation` call).
typedef OnLocationChanged<T> = T Function(T state, RouteInformation location);

/// {@template flow_builder}
/// [FlowBuilder] abstracts navigation and exposes a declarative routing API
/// based on a [state].
///
/// By default completing a flow results in the flow being popped from
/// the navigation stack with the resulting flow state.
///
/// To override the default behavior, provide an
/// implementation for `onComplete`.
///
/// ```dart
/// FlowBuilder<MyFlowState>(
///   state: MyFlowState.initial(),
///   onGeneratePages: (state, pages) {...},
///   onComplete: (state) {
///     // do something when flow is completed...
///   }
/// )
/// ```
/// {@endtemplate}
class FlowBuilder<T> extends StatefulWidget {
  /// {@macro flow_builder}
  const FlowBuilder({
    required this.onGeneratePages,
    this.state,
    this.onComplete,
    this.controller,
    this.onLocationChanged,
    this.observers = const <NavigatorObserver>[],
    this.clipBehavior = Clip.hardEdge,
    super.key,
  })  : assert(
          state != null || controller != null,
          'requires either state or controller',
        ),
        assert(
          !(state != null && controller != null),
          'cannot provide controller and state',
        );

  /// Builds a [List<Page>] based on the current state.
  final OnGeneratePages<T> onGeneratePages;

  /// Optional [ValueSetter<T>] which is invoked when the
  /// flow has been completed with the final flow state.
  final ValueSetter<T>? onComplete;

  /// The state of the flow.
  final T? state;

  /// Optional [FlowController] which will be used in the current flow.
  /// If not provided, a [FlowController] instance will be created internally.
  final FlowController<T>? controller;

  /// Optional callback invoked with the current [RouteInformation] to
  /// derive an updated flow state, both at cold start (the platform's
  /// default route) and at runtime (a system `pushRouteInformation` call,
  /// e.g. a deep link received while the app is in the foreground).
  ///
  /// Only the outermost (root) [FlowBuilder] — one with no ancestor
  /// [FlowBuilder] — reacts to system-level deep links. A nested
  /// [FlowBuilder] should derive its own initial state from the location
  /// its parent hands it when constructing its page.
  ///
  /// Has no effect if [state] is not provided (i.e. when using
  /// [controller]), and has no effect on how the flow pops.
  final OnLocationChanged<T>? onLocationChanged;

  /// A list of [NavigatorObserver] for this [FlowBuilder].
  final List<NavigatorObserver> observers;

  /// In cases where clipping is not desired, consider setting this property to
  /// [Clip.none].
  ///
  /// Defaults to [Clip.hardEdge].
  final Clip clipBehavior;

  @override
  State<FlowBuilder<T>> createState() => _FlowBuilderState<T>();
}

class _FlowBuilderState<T> extends State<FlowBuilder<T>> {
  late FlowController<T> _controller;

  final _history = ListQueue<T>();
  var _pages = <Page<dynamic>>[];
  var _didPop = false;
  late final bool _isRootFlow;
  late final GlobalObjectKey<NavigatorState> _navigatorKey;
  NavigatorState? get _navigator => _navigatorKey.currentState;
  T get _state => _controller.state;
  bool get _canPop => _pages.length > 1 || (_navigator?.canPop() ?? false);

  @override
  void initState() {
    super.initState();
    _navigatorKey = GlobalObjectKey<NavigatorState>(this);
    _isRootFlow =
        context.getElementForInheritedWidgetOfExactType<_FlowScope>() == null;
    _SystemNavigationObserver.add(_pop);

    var initialState = widget.state;
    final onLocationChanged = widget.onLocationChanged;
    if (_isRootFlow && onLocationChanged != null && initialState != null) {
      _SystemNavigationObserver.addLocationInterceptor(
        _onSystemLocationChanged,
      );
      final defaultLocation = RouteInformation(
        uri: Uri.parse(
          WidgetsBinding.instance.platformDispatcher.defaultRouteName,
        ),
      );
      initialState = onLocationChanged(initialState, defaultLocation);
    }

    _controller = _initController(initialState);
    _pages = widget.onGeneratePages(_state, List.of(_pages));
    _history.add(_state);
  }

  Future<bool> _onSystemLocationChanged(RouteInformation location) async {
    if (!mounted) return false;
    final onLocationChanged = widget.onLocationChanged;
    if (onLocationChanged == null) return false;
    _controller.update((state) => onLocationChanged(state, location));
    return true;
  }

  @override
  void didUpdateWidget(FlowBuilder<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) {
      _removeListeners(dispose: oldWidget.controller == null);
      _controller = _initController(widget.state);
      _pages = widget.onGeneratePages(_state, List.of(_pages));
      _history
        ..clear()
        ..add(_state);
    } else if (oldWidget.controller != widget.controller) {
      _removeListeners(dispose: oldWidget.controller == null);
      _controller = widget.controller ?? _initController(_controller.state);
      _pages = widget.onGeneratePages(_state, List.of(_pages));
      _history
        ..clear()
        ..add(_state);
    }
  }

  FlowController<T> _initController(T? state) {
    // ignore: null_check_on_nullable_type_parameter
    return _controller = (widget.controller ?? FlowController(state!))
      ..addListener(_listener);
  }

  void _removeListeners({required bool dispose}) {
    _controller.removeListener(_listener);
    if (dispose) _controller.dispose();
  }

  @override
  void dispose() {
    _SystemNavigationObserver.remove(_pop);
    if (_isRootFlow && widget.onLocationChanged != null) {
      _SystemNavigationObserver.removeLocationInterceptor(
        _onSystemLocationChanged,
      );
    }
    _removeListeners(dispose: widget.controller == null);
    super.dispose();
  }

  Future<bool> _pop() async {
    if (mounted) {
      final popHandled = await _navigator?.maybePop() ?? false;
      if (popHandled) return true;
      if (mounted && !_canPop) _navigator?.pop();
      return false;
    }
    return false;
  }

  void _listener() {
    if (_controller.completed) {
      _controller.removeListener(_listener);
      if (widget.onComplete != null) return widget.onComplete!(_state);
      if (mounted) return Navigator.of(context).pop(_state);
    }

    if (_didPop) {
      _didPop = false;
      return;
    }

    setState(() {
      _pages = widget.onGeneratePages(_state, List.of(_pages));
      _history.add(_state);
    });
  }

  @override
  Widget build(BuildContext context) {
    return _FlowScope(
      child: _InheritedFlowController(
        controller: _controller,
        child: _ConditionalPopScope(
          condition: _canPop,
          child: Navigator(
            key: _navigatorKey,
            pages: _pages,
            observers: widget.observers,
            clipBehavior: widget.clipBehavior,
            onPopPage: (route, dynamic result) {
              if (_history.length > 1) {
                _history.removeLast();
                _didPop = true;
                _controller.update((_) => _history.last);
              }
              if (_pages.length > 1) {
                _pages.removeLast();
              }
              setState(() {});
              route.onPopInvoked(true);
              return route.didPop(result);
            },
          ),
        ),
      ),
    );
  }
}

class _InheritedFlowController<T> extends InheritedWidget {
  const _InheritedFlowController({
    required this.controller,
    required super.child,
    super.key,
  });

  final FlowController<T> controller;

  static FlowController<T> of<T>(BuildContext context) {
    final inheritedFlowController = context
        .getElementForInheritedWidgetOfExactType<_InheritedFlowController<T>>()
        ?.widget as _InheritedFlowController<T>?;
    if (inheritedFlowController == null) {
      throw FlutterError('''
        context.flow<$T>() called with a context that does not contain a FlowBuilder of type $T.

        This can happen if the context you used comes from a widget above the FlowBuilder.

        The context used was: $context
        ''');
    }
    return inheritedFlowController.controller;
  }

  @override
  bool updateShouldNotify(_InheritedFlowController<T> oldWidget) =>
      oldWidget.controller != controller;
}

/// {@template flow_extension}
/// Extension on [BuildContext] which exposes the ability to access
/// a [FlowController].
/// {@endtemplate}
extension FlowX on BuildContext {
  /// {@macro flow_extension}
  FlowController<T> flow<T>() => _InheritedFlowController.of<T>(this);
}

/// {@template flow_controller}
/// A controller which exposes APIs to [update] and [complete]
/// the current flow.
/// {@endtemplate}
class FlowController<T> extends ChangeNotifier {
  /// {@macro flow_controller}
  FlowController(T state) : this._(state);

  FlowController._(this._state);

  T _state;

  /// The current state of the flow.
  T get state => _state;

  bool _completed = false;

  /// Whether the current flow has been completed.
  bool get completed => _completed;

  /// [update] can be called to update the current flow state.
  /// [update] takes a closure which exposes the current flow state
  /// and is responsible for returning the new flow state.
  ///
  /// When [update] is called, the `builder` method of the corresponding
  /// [FlowBuilder] will be called with the new flow state.
  void update(FlowCallback<T> callback) {
    _state = callback(_state);
    notifyListeners();
  }

  /// [complete] can be called to complete the current flow.
  /// [complete] takes a closure which exposes the current flow state
  /// and is responsible for returning the new flow state.
  ///
  /// When [complete] is called, the flow is popped with the new flow state.
  void complete([FlowCallback<T>? callback]) {
    _completed = true;
    final nextState = callback?.call(_state) ?? _state;
    _state = nextState;
    notifyListeners();
  }

  /// Register a closure to be called when the flow state changes.
  @mustCallSuper
  @override
  void addListener(VoidCallback listener) => super.addListener(listener);

  /// Remove a previously registered closure from the list of closures that the
  /// object notifies.
  @mustCallSuper
  @override
  void removeListener(VoidCallback listener) => super.removeListener(listener);
}

/// {@template fake_flow_controller}
/// A concrete [FlowController] implementation that has no impact
/// on flow navigation.
///
/// This implementation is intended to be used for testing purposes.
/// {@endtemplate}
class FakeFlowController<T> extends FlowController<T> {
  /// {@macro fake_flow_controller}
  FakeFlowController(super.state);

  @override
  T get state => _state;

  @override
  bool get completed => _completed;

  @override
  void update(FlowCallback<T> callback) {
    _state = callback(_state);
  }

  @override
  void complete([FlowCallback<T>? callback]) {
    _completed = true;
    if (callback != null) _state = callback(_state);
  }
}

class _ConditionalPopScope extends StatelessWidget {
  const _ConditionalPopScope({required this.condition, required this.child});

  final bool condition;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return condition ? PopScope(canPop: false, child: child) : child;
  }
}

/// Marker widget used to detect whether a [FlowBuilder] has an ancestor
/// [FlowBuilder], so only the outermost (root) one reacts to system-level
/// deep links.
class _FlowScope extends InheritedWidget {
  const _FlowScope({required super.child});

  @override
  bool updateShouldNotify(_FlowScope oldWidget) => false;
}

abstract class _SystemNavigationObserver implements WidgetsBinding {
  static final _interceptors = ListQueue<ValueGetter<Future<bool>>>();
  static final _locationInterceptors =
      ListQueue<Future<bool> Function(RouteInformation)>();

  static void add(ValueGetter<Future<bool>> interceptor) {
    _interceptors.addFirst(interceptor);
    SystemChannels.navigation.setMethodCallHandler(_handleSystemNavigation);
  }

  static void remove(ValueGetter<Future<bool>> interceptor) {
    _interceptors.remove(interceptor);
  }

  static void addLocationInterceptor(
    Future<bool> Function(RouteInformation) interceptor,
  ) {
    _locationInterceptors.addFirst(interceptor);
  }

  static void removeLocationInterceptor(
    Future<bool> Function(RouteInformation) interceptor,
  ) {
    _locationInterceptors.remove(interceptor);
  }

  static Future<dynamic> _handleSystemNavigation(MethodCall methodCall) {
    switch (methodCall.method) {
      case 'popRoute':
        return _popRoute();
      case 'pushRoute':
        return _pushRoute(methodCall.arguments);
      case 'pushRouteInformation':
        return _pushRouteInformation(methodCall.arguments);
      default:
        return Future<dynamic>.value();
    }
  }

  static Future<dynamic> _popRoute() async {
    for (final interceptor in _interceptors) {
      final preventDefault = await interceptor();
      if (preventDefault) return Future<dynamic>.value();
    }
    return WidgetsBinding.instance.handlePopRoute();
  }

  static Future<dynamic> _pushRoute(dynamic arguments) async {
    if (arguments is String) {
      return WidgetsBinding.instance.handlePushRoute(arguments);
    } else {
      return Future<dynamic>.value();
    }
  }

  // Forwards `pushRouteInformation` (the method Navigator 2.0 Routers use
  // for deep links) to `WidgetsBinding`, whose default handler this class
  // otherwise replaces. Without this, any coexisting Router-based package
  // (go_router, auto_route, MaterialApp.router) silently stops receiving
  // deep links the moment a FlowBuilder mounts (felangel/flow_builder#117).
  //
  // A root FlowBuilder with `onLocationChanged` set gets first chance at the
  // location via `_locationInterceptors` (mirroring `_popRoute`'s
  // try-mine-then-fallback shape above). If none claim it, it falls through
  // to `WidgetsBinding.handlePushRoute` — the only publicly exposed method
  // that performs the same observer fan-out (`didPushRouteInformation`) the
  // framework's own `pushRouteInformation` handling would, so other
  // Router-based packages keep working either way.
  static Future<dynamic> _pushRouteInformation(dynamic arguments) async {
    if (arguments is Map) {
      final location = arguments['location'] as String?;
      if (location == null) return Future<dynamic>.value();
      final routeInformation = RouteInformation(
        uri: Uri.parse(location),
        state: arguments['state'],
      );
      for (final interceptor in _locationInterceptors) {
        final handled = await interceptor(routeInformation);
        if (handled) return Future<dynamic>.value();
      }
      return WidgetsBinding.instance.handlePushRoute(location);
    } else {
      return Future<dynamic>.value();
    }
  }
}
