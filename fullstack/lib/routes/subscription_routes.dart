import 'package:flint_dart/flint_dart.dart';
import 'package:backend/controllers/subscription_controller.dart';
import 'package:backend/middlewares/auth_middleware.dart';

class SubscriptionRoutes extends RouteGroup {
  @override
  String get prefix => '/subscriptions';

  @override
  List<Middleware> get middlewares => [];

  @override
  void register(Flint app) {
    final auth = AuthMiddleware();

    // GET /subscriptions — own subs (customer) or all (admin)
    app.get(
      '/',
      auth.handle(
        useController(SubscriptionController.new, (c) => c.index()),
      ),
    );

    // GET /subscriptions/:id
    app.get(
      '/:id',
      auth.handle(
        useController(SubscriptionController.new, (c) => c.show()),
      ),
    );

    // POST /subscriptions — create subscription + trigger provisioning
    app.post(
      '/',
      auth.handle(
        useController(SubscriptionController.new, (c) => c.create()),
      ),
    );

    // POST /subscriptions/:id/suspend
    app.post(
      '/:id/suspend',
      auth.handle(
        useController(SubscriptionController.new, (c) => c.suspend()),
      ),
    );

    // POST /subscriptions/:id/unsuspend
    app.post(
      '/:id/unsuspend',
      auth.handle(
        useController(SubscriptionController.new, (c) => c.unsuspend()),
      ),
    );

    // POST /subscriptions/:id/switch-plan
    app.post(
      '/:id/switch-plan',
      auth.handle(
        useController(SubscriptionController.new, (c) => c.switchPlan()),
      ),
    );

    // POST /subscriptions/:id/sso
    app.post(
      '/:id/sso',
      auth.handle(
        useController(SubscriptionController.new, (c) => c.createSsoSession()),
      ),
    );

    // POST /subscriptions/:id/wordpress/install
    app.post(
      '/:id/wordpress/install',
      auth.handle(
        useController(SubscriptionController.new, (c) => c.installWordPress()),
      ),
    );

    // Native File Manager & AI Coder file endpoints
    app.get(
      '/:id/files',
      auth.handle(
        useController(SubscriptionController.new, (c) => c.listFiles()),
      ),
    );
    app.get(
      '/:id/files/read',
      auth.handle(
        useController(SubscriptionController.new, (c) => c.readFile()),
      ),
    );
    app.post(
      '/:id/files/write',
      auth.handle(
        useController(SubscriptionController.new, (c) => c.writeFile()),
      ),
    );
    app.delete(
      '/:id/files',
      auth.handle(
        useController(SubscriptionController.new, (c) => c.deleteFile()),
      ),
    );

    // DELETE /subscriptions/:id — cancel + deprovision
    app.delete(
      '/:id',
      auth.handle(
        useController(SubscriptionController.new, (c) => c.cancel()),
      ),
    );
  }
}
