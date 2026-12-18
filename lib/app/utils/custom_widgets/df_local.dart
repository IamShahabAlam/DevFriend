import 'package:get/get.dart';

/// Gives a widget its own [GetxController], so local UI state (text fields, toggles, animations)
/// needs no StatefulWidget and no setState.
///
/// - [create] runs once, when the widget first enters the tree; `onInit` runs right after it.
/// - `onClose` runs when the widget leaves the tree: dispose text, focus, scroll and animation
///   controllers there.
/// - The controller is not registered with Get, so any number of instances can exist at once
///   (rows in a list, nested tree nodes, dialogs).
/// - Rebuild with `controller.update()`, or wrap parts in `Obx` and use Rx fields.
/// - When the parent passes new values, read them from the widget's own fields in [builder], or
///   pass [didUpdate] to copy them into the controller (it runs with the new widget's values).
///
/// ```dart
/// DfLocal<ColorFieldController>(
///   create: () => ColorFieldController(value.hex),
///   didUpdate: (c) => c.sync(value),
///   builder: (c) => TextField(controller: c.text, ...),
/// )
/// ```
class DfLocal<T extends GetxController> extends GetBuilder<T> {
  DfLocal({super.key, required T Function() create, required super.builder, void Function(T controller)? didUpdate})
    : _create = create,
      super(
        global: false,
        dispose: (state) => state.controller?.onDelete(),
        didUpdateWidget: didUpdate == null ? null : (_, state) => didUpdate(state.controller as T),
      );

  final T Function() _create;

  /// Read by GetBuilder only once, when its element is created, so [create] runs once per widget.
  @override
  T? get init => _create();
}
