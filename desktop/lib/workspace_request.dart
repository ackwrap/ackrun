/// A request to the authenticated, loopback-only Ackwrap management API.
/// Paths are relative to `/api/v1` and each segment is encoded by the client.
typedef WorkspaceRequest =
    Future<Object?> Function(
      String method,
      List<String> path, {
      Map<String, String>? query,
      Map<String, Object?>? body,
    });

abstract interface class WorkspaceTransport {
  WorkspaceRequest get workspaceRequest;
}
