import 'package:flint_dart/ui.dart';

import 'component_registry.dart';
import 'middleware/auth_middleware.dart';

void main() {
  createFlintApp(
    '#app',
    registry: componentRegistry,
    middlewares: [requireAuth],
  );
}
