import Foundation

@MainActor
public final class SupersedingExecutionSession {
    private let generationGate: GenerationGate
    private let worker: SupersedingDetachedWorker
    private var schedulingTask: Task<Void, Never>?
    public private(set) var generation = 0

    public init(cancelInFlight: Bool = true) {
        let generationGate = GenerationGate()
        self.generationGate = generationGate
        self.worker = SupersedingDetachedWorker(
            cancelInFlight: cancelInFlight,
            generationGate: generationGate
        )
    }

    deinit {
        schedulingTask?.cancel()
        generationGate.invalidate(before: Int.max)
        let worker = worker
        Task {
            await worker.invalidate(before: Int.max)
        }
    }

    public func isCurrent(_ generation: Int) -> Bool {
        self.generation == generation
    }

    public func schedule<Output: Sendable>(
        debounce: Duration = .zero,
        operation: @escaping @Sendable (
            _ shouldCancel: @escaping @Sendable () -> Bool
        ) throws -> Output,
        publish: @escaping @MainActor (_ generation: Int, _ output: Output) -> Void
    ) {
        schedulingTask?.cancel()
        schedulingTask = nil
        generation &+= 1

        let currentGeneration = generation
        generationGate.invalidate(before: currentGeneration)
        let worker = self.worker

        schedulingTask = Task { [weak self] in
            await worker.invalidate(before: currentGeneration)

            do {
                if debounce > .zero {
                    try await Task.sleep(for: debounce)
                }
                try Task.checkCancellation()
                guard self?.generation == currentGeneration else { return }

                await worker.submit(
                    generation: currentGeneration,
                    operation: operation,
                    completion: { [weak self] completedGeneration, output in
                        guard let self else { return }
                        await MainActor.run {
                            guard self.generation == completedGeneration else { return }
                            self.schedulingTask = nil
                            publish(completedGeneration, output)
                        }
                    }
                )
            } catch is CancellationError {
            } catch {
            }
        }
    }

    public func invalidate() {
        schedulingTask?.cancel()
        schedulingTask = nil
        generation &+= 1
        generationGate.invalidate(before: generation)

        let currentGeneration = generation
        let worker = self.worker
        Task {
            await worker.invalidate(before: currentGeneration)
        }
    }
}
