import 'package:backend/controllers/plesk_import_controller.dart';
import 'package:backend/middlewares/auth_middleware.dart';
import 'package:flint_dart/flint_dart.dart';

class PleskImportRoutes extends RouteGroup {
  @override
  String get prefix => '/migrations/plesk';

  @override
  List<Middleware> get middlewares => [];

  @override
  void register(Flint app) {
    final auth = AuthMiddleware();

    app.post(
      '/preview',
      auth.handle(
        useController(PleskImportController.new, (c) => c.preview()),
      ),
    );
    app.post(
      '/import',
      auth.handle(
        useController(PleskImportController.new, (c) => c.importFromPlesk()),
      ),
    );
  }
}
