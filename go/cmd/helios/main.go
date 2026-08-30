// Command helios is the workflow execution engine entrypoint.
//
// This is the only place that knows about concrete types: it loads config,
// constructs the pgx pool, the operator registry, the engine and the HTTP
// server, wires them together by hand, and hands every one of them the same
// cancellable context. Dependency injection is explicit here so that every
// other package can declare the narrow interface it needs and stay testable.
package main

func main() {
	// TODO: signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	// so SIGTERM cancels the root context and R8's graceful drain has something
	// to hang off.
}
