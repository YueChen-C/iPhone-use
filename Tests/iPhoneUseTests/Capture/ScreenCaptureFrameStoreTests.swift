import CoreVideo
import Foundation
import XCTest

@testable import iPhoneUse

final class ScreenCaptureFrameStoreTests: XCTestCase {
    private final class ProbeScreen: CaptureProbeScreen {
        var captureRun: UInt64 = 1
        let frames = ScreenCaptureFrameStore()

        func observationFrame() -> ScreenCaptureFrameStore.Snapshot? { frames.snapshot() }
    }

    private func buffer(width: Int = 8, height: Int = 6) throws -> CVPixelBuffer {
        var value: CVPixelBuffer?
        let result = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &value)
        XCTAssertEqual(result, kCVReturnSuccess)
        return try XCTUnwrap(value)
    }

    func testProbeFreshnessRejectsRepeatedOldAndFutureFrames() {
        XCTAssertFalse(CaptureFrameFreshness.isUsable(sequence: 4, after: 4, receivedAt: 10, now: 10))
        XCTAssertFalse(CaptureFrameFreshness.isUsable(sequence: 3, after: 4, receivedAt: 10, now: 10))
        XCTAssertFalse(CaptureFrameFreshness.isUsable(sequence: 5, after: 4, receivedAt: 8, now: 10))
        XCTAssertFalse(CaptureFrameFreshness.isUsable(sequence: 5, after: 4, receivedAt: 11, now: 10))
        XCTAssertFalse(CaptureFrameFreshness.isUsable(
            sequence: 5, after: 4, receivedAt: 10, now: 10, afterReceivedAt: 10))
        XCTAssertTrue(CaptureFrameFreshness.isUsable(
            sequence: 5, after: 4, receivedAt: 10.1, now: 10.2, afterReceivedAt: 10))
        XCTAssertTrue(CaptureFrameFreshness.isUsable(sequence: 5, after: 4, receivedAt: 9.5, now: 10))
    }

    func testProbeBatchRetainsEarlyFrameInEitherScreenOrder() throws {
        let pixel = try buffer()
        for slowFirst in [true, false] {
            let slow = ProbeScreen(), fast = ProbeScreen()
            let screens = slowFirst ? [slow, fast] : [fast, slow]
            let runs = Dictionary(uniqueKeysWithValues: screens.map { (ObjectIdentifier($0), $0.captureRun) })
            var cursors: [ObjectIdentifier: UInt64] = [:]
            var time = 0.0
            let batch = try XCTUnwrap(DeviceRegistry.freshProbeThumbnails(
                screens, lastSequences: &cursors, expectedCaptureRuns: runs, afterReceivedAt: 0,
                width: 4, height: 3, fullResolutionScreen: ObjectIdentifier(fast), now: { time },
                sleep: { interval in
                    let previous = time
                    time += interval
                    for arrival in [0.1, 0.4] where previous < arrival && time >= arrival {
                        fast.frames.publish(pixel, receivedAt: arrival)
                    }
                    if previous < 0.5 && time >= 0.5 { slow.frames.publish(pixel, receivedAt: 0.5) }
                }))
            XCTAssertEqual(batch.map { $0.receivedAt }, slowFirst ? [0.5, 0.1] : [0.1, 0.5])
            XCTAssertEqual(batch[slowFirst ? 1 : 0].fullResolutionPixels?.count, 8 * 6)
            XCTAssertNil(batch[slowFirst ? 0 : 1].fullResolutionPixels)
            XCTAssertEqual(fast.frames.snapshot()?.sequence, 2)
            XCTAssertEqual(cursors, [ObjectIdentifier(slow): 1, ObjectIdentifier(fast): 1])
            XCTAssertEqual(time, 0.5, accuracy: 0.011)
        }
    }

    func testProbeBatchUsesFrameArrivalWhenPollWakesAfterDeadline() throws {
        let pixel = try buffer()
        let budget = CaptureFrameFreshness.probeWaitBudget
        for arrival in [budget, budget + 0.001] {
            let screen = ProbeScreen()
            let key = ObjectIdentifier(screen)
            var cursors: [ObjectIdentifier: UInt64] = [:]
            var time = 0.0
            let batch = DeviceRegistry.freshProbeThumbnails(
                [screen], lastSequences: &cursors, expectedCaptureRuns: [key: screen.captureRun],
                afterReceivedAt: 0, width: 4, height: 3, now: { time }, sleep: { _ in
                    time = budget + 0.01
                    screen.frames.publish(pixel, receivedAt: arrival)
                })
            XCTAssertEqual(batch?.first?.receivedAt, arrival == budget ? budget : nil)
            XCTAssertEqual(cursors[key], arrival == budget ? 1 : nil)
        }
    }

    func testProbeBatchTimeoutAndRestartDiscardAllCursors() throws {
        let pixel = try buffer()
        for restart in [false, true] {
            let fast = ProbeScreen(), slow = ProbeScreen()
            let screens = [fast, slow]
            let runs = Dictionary(uniqueKeysWithValues: screens.map { (ObjectIdentifier($0), $0.captureRun) })
            fast.frames.publish(pixel, receivedAt: 0.01)
            slow.frames.publish(pixel, receivedAt: 0)
            let initial = [ObjectIdentifier(slow): UInt64(1)]
            var cursors = initial
            var time = 0.01
            let result = DeviceRegistry.freshProbeThumbnails(
                screens, lastSequences: &cursors, expectedCaptureRuns: runs, afterReceivedAt: 0,
                width: 4, height: 3, now: { time }, sleep: { interval in
                    time += interval
                    if restart {
                        fast.captureRun += 1
                        slow.frames.publish(pixel, receivedAt: time)
                    }
                })
            XCTAssertNil(result)
            XCTAssertEqual(cursors, initial)
            XCTAssertEqual(time - 0.01, restart ? 0.01 : CaptureFrameFreshness.probeWaitBudget, accuracy: 0.0001)
        }
    }

    func testExpectedPhysicalDimensionsRejectCrossRoutedFramesBeforeEncoding() throws {
        let store = ScreenCaptureFrameStore()
        store.publish(try buffer(width: 8, height: 6), receivedAt: 1)
        let frame = try XCTUnwrap(store.snapshot())
        XCTAssertTrue(ScreenCaptureSource.accepts(frame, expectedSize: CGSize(width: 8, height: 6)))
        XCTAssertFalse(ScreenCaptureSource.accepts(frame, expectedSize: CGSize(width: 6, height: 8)))
        XCTAssertFalse(ScreenCaptureSource.accepts(frame, expectedSize: CGSize(width: 16, height: 9)))
        XCTAssertTrue(ScreenCaptureSource.accepts(frame, expectedSize: nil))
    }

    func testSnapshotKeepsBufferSequenceAndTimestampTogether() throws {
        let store = ScreenCaptureFrameStore()
        XCTAssertNil(store.snapshot())

        store.publish(try buffer(width: 8), receivedAt: 10)
        let first = try XCTUnwrap(store.snapshot())
        XCTAssertEqual(CVPixelBufferGetWidth(first.buffer), 8)
        XCTAssertEqual(first.receivedAt, 10)

        store.publish(try buffer(width: 16), receivedAt: 12)
        let second = try XCTUnwrap(store.snapshot())
        XCTAssertGreaterThan(second.sequence, first.sequence)
        XCTAssertEqual(CVPixelBufferGetWidth(second.buffer), 16)
        XCTAssertEqual(second.receivedAt, 12)
        XCTAssertEqual(CVPixelBufferGetWidth(first.buffer), 8, "an acquired snapshot must retain its own frame")
        XCTAssertEqual(first.receivedAt, 10)
    }

    func testConcurrentPublicationCannotMixFrameAndMetadata() throws {
        let store = ScreenCaptureFrameStore()
        let buffers = try (2...17).map { try buffer(width: $0) }

        DispatchQueue.concurrentPerform(iterations: 256) { index in
            let value = buffers[index % buffers.count]
            let timestamp = TimeInterval(CVPixelBufferGetWidth(value))
            store.publish(value, receivedAt: timestamp)
            guard let snapshot = store.snapshot() else { return XCTFail("a published frame must be available") }
            XCTAssertEqual(TimeInterval(CVPixelBufferGetWidth(snapshot.buffer)), snapshot.receivedAt)
        }

        XCTAssertNotNil(store.snapshot())
    }

    func testEncodedObservationRetainsItsFramePixelsAndReceiveTime() throws {
        let store = ScreenCaptureFrameStore()
        store.publish(try buffer(width: 8, height: 6), receivedAt: 10)
        let retained = try XCTUnwrap(store.snapshot())
        store.publish(try buffer(width: 16, height: 12), receivedAt: 12)
        let encoded = try XCTUnwrap(ScreenCaptureSource.snapshot(retained, png: true))
        let decoded = ScreenOCR.recognize(encoded.data, recognition: { _ in [] })
        XCTAssertEqual(decoded.width, 8); XCTAssertEqual(decoded.height, 6)
        XCTAssertEqual(encoded.receivedAt, 10)
        XCTAssertEqual(store.snapshot()?.receivedAt, 12)
    }

    func testPublishReportsFirstFrameOnlyOnceAndFalseWhenStoppedOrInvalid() throws {
        let store = ScreenCaptureFrameStore()
        XCTAssertFalse(store.publish(try buffer(), receivedAt: -1))
        XCTAssertFalse(store.publish(try buffer(), receivedAt: .nan))
        XCTAssertNil(store.snapshot())

        XCTAssertTrue(store.publish(try buffer(width: 8), receivedAt: 10))
        XCTAssertFalse(store.publish(try buffer(width: 16), receivedAt: 11))

        store.stop()
        XCTAssertFalse(store.publish(try buffer(width: 24), receivedAt: 12))
        store.resume()
        XCTAssertFalse(store.publish(try buffer(width: 24), receivedAt: 13))
    }

    func testRestartAdvancesRunAndDiscardsPriorPixelsWithoutResettingFrameSequence() throws {
        let store = ScreenCaptureFrameStore()
        let queue = DispatchQueue(label: "capture-lifecycle-tests.run")
        let session = MockCaptureRunningSession(onStart: {})
        let lifecycle = CaptureSourceLifecycle(session: session, frames: store, queue: queue)
        XCTAssertTrue(store.publish(try buffer(), receivedAt: 10))
        XCTAssertEqual(lifecycle.captureRun, 0)
        XCTAssertTrue(lifecycle.restart())
        queue.sync {}
        XCTAssertEqual(lifecycle.captureRun, 1)
        XCTAssertNil(store.snapshot(), "previous run's pixels cannot be identity evidence")
        XCTAssertTrue(store.publish(try buffer(), receivedAt: 11))
        XCTAssertEqual(store.snapshot()?.sequence, 2)
    }

    func testEmptyRecoveryReconfiguresWhileStoppedAndDoesNotDropAFirstFrame() throws {
        let store = ScreenCaptureFrameStore()
        let queue = DispatchQueue(label: "capture-lifecycle-tests.reopen")
        let session = MockCaptureRunningSession()
        let lifecycle = CaptureSourceLifecycle(session: session, frames: store, queue: queue)
        let pixel = try buffer()
        lifecycle.start()
        queue.sync {}

        XCTAssertTrue(lifecycle.restart(onlyIfEmpty: true) {
            XCTAssertFalse(session.isRunning)
            XCTAssertEqual(store.publishOutcome(pixel), .rejected)
        })
        queue.sync {}
        XCTAssertEqual(lifecycle.captureRun, 1)
        XCTAssertEqual(session.startCount, 2)
        XCTAssertEqual(session.stopCount, 1)
        XCTAssertEqual(store.publishOutcome(pixel), .firstFrame)
        XCTAssertFalse(lifecycle.restart(onlyIfEmpty: true) { XCTFail("healthy stream was restarted") })
        XCTAssertEqual(lifecycle.captureRun, 1)
        XCTAssertEqual(store.snapshot()?.sequence, 1)
    }

    func testLifecycleStopAndWaitDrainsInFlightRestartAndPreventsFramePublication() throws {
        let store = ScreenCaptureFrameStore()
        let queue = DispatchQueue(label: "capture-lifecycle-tests.interleave")
        let enteredStart = expectation(description: "restart entered startRunning")
        let releaseStart = DispatchSemaphore(value: 0)
        let session = MockCaptureRunningSession(onStart: {
            enteredStart.fulfill()
            releaseStart.wait()
        })
        let lifecycle = CaptureSourceLifecycle(session: session, frames: store, queue: queue)

        XCTAssertTrue(lifecycle.restart())
        // Session starts are globally throttled by one second; allow that settle
        // window plus CI queue scheduling before treating a missing start as a failure.
        wait(for: [enteredStart], timeout: 3.0)

        let stopCompleted = expectation(description: "stopAndWait completed")
        DispatchQueue.global().async {
            XCTAssertTrue(lifecycle.stopAndWait(timeout: 1.0))
            stopCompleted.fulfill()
        }

        // Wait briefly until stop() acquires stateLock (not blocked by startRunning!)
        // and flips lifecycle.isStopped while startRunning() is still blocked.
        let deadline = Date().addingTimeInterval(0.5)
        while !lifecycle.isStopped, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }
        XCTAssertTrue(lifecycle.isStopped, "stop() must not block on stateLock while startRunning() runs")
        XCTAssertFalse(store.publish(try buffer(width: 8), receivedAt: 30))

        releaseStart.signal()
        wait(for: [stopCompleted], timeout: 1.0)

        XCTAssertFalse(session.isRunning)
        XCTAssertGreaterThanOrEqual(session.stopCount, 2)
        XCTAssertFalse(lifecycle.restart())
        XCTAssertFalse(store.publish(try buffer(width: 16), receivedAt: 31))
        XCTAssertNil(store.snapshot())
    }

    func testLifecycleStopAndWaitRespectsTimeoutWhenSessionBlocks() throws {
        let store = ScreenCaptureFrameStore()
        let queue = DispatchQueue(label: "capture-lifecycle-tests.timeout")
        let enteredStart = expectation(description: "start entered startRunning")
        let releaseStart = DispatchSemaphore(value: 0)
        let session = MockCaptureRunningSession(onStart: {
            enteredStart.fulfill()
            releaseStart.wait()
        })
        let lifecycle = CaptureSourceLifecycle(session: session, frames: store, queue: queue)

        lifecycle.start()
        // This shares the process-wide session-start throttle with other tests.
        wait(for: [enteredStart], timeout: 3.0)

        let started = ProcessInfo.processInfo.systemUptime
        let drained = lifecycle.stopAndWait(timeout: 0.03)
        let elapsed = ProcessInfo.processInfo.systemUptime - started

        XCTAssertFalse(drained)
        XCTAssertLessThan(elapsed, 0.5)
        XCTAssertTrue(lifecycle.isStopped)
        XCTAssertFalse(store.publish(try buffer(width: 8), receivedAt: 40))

        let cleanupDone = expectation(description: "queue drained after release")
        releaseStart.signal()
        queue.async { cleanupDone.fulfill() }
        wait(for: [cleanupDone], timeout: 1.0)
        XCTAssertFalse(session.isRunning)
    }

    func testShutdownCoordinatorSharesDeadlineAndNeverRestoresUSBBeforeCaptureDrains() {
        let notifyQueue = DispatchQueue(label: "capture-shutdown-tests.notify")

        // Case 1: Capture source blocks past deadline -> stop returns within deadline,
        // captureDrained == false, usbRestored == false, and USB restore has NOT run early.
        let releaseCaptureStop = DispatchSemaphore(value: 0)
        let blockedSource = MockStoppableCaptureSource { completion in
            DispatchQueue.global().async {
                releaseCaptureStop.wait()
                completion?()
            }
        }
        let restoreLock = NSLock()
        var usbRestoreCalls = 0
        let postDrainUSBFinished = expectation(description: "USB restore ran after capture eventually drained")

        let t0 = ProcessInfo.processInfo.systemUptime
        let blockedCaptureResult = CaptureShutdownCoordinator.stop(
            waitTimeout: 0.04,
            activeSources: [blockedSource],
            notifyQueue: notifyQueue,
            restoreAllUSB: { _ in
                restoreLock.withLock { usbRestoreCalls += 1 }
                postDrainUSBFinished.fulfill()
                return true
            })
        let elapsed1 = ProcessInfo.processInfo.systemUptime - t0
        XCTAssertEqual(
            blockedCaptureResult,
            ScreenCaptureStopResult(initiated: true, captureDrained: false, usbRestored: false))
        XCTAssertLessThan(elapsed1, 0.5)
        XCTAssertEqual(
            restoreLock.withLock { usbRestoreCalls },
            0,
            "USB configuration restore must not run while capture session is still draining")
        releaseCaptureStop.signal()
        wait(for: [postDrainUSBFinished], timeout: 1.0)

        // Case 2: Capture drains promptly, USB restore blocks past remaining shared deadline ->
        // stop returns within deadline with captureDrained == true, usbRestored == false.
        let fastSource = MockStoppableCaptureSource { completion in completion?() }
        let releaseUSBRestore = DispatchSemaphore(value: 0)
        let usbEntered = expectation(description: "USB restore started")
        let t1 = ProcessInfo.processInfo.systemUptime
        let blockedUSBResult = CaptureShutdownCoordinator.stop(
            waitTimeout: 0.04,
            activeSources: [fastSource],
            notifyQueue: notifyQueue,
            restoreAllUSB: { _ in
                usbEntered.fulfill()
                releaseUSBRestore.wait()
                return true
            })
        let elapsed2 = ProcessInfo.processInfo.systemUptime - t1
        XCTAssertEqual(
            blockedUSBResult,
            ScreenCaptureStopResult(initiated: true, captureDrained: true, usbRestored: false))
        XCTAssertLessThan(elapsed2, 0.5)
        wait(for: [usbEntered], timeout: 1.0)
        releaseUSBRestore.signal()
        notifyQueue.sync {}

        // Case 3: Both capture drain and USB restore succeed within shared deadline.
        var eventOrder: [String] = []
        let cleanSource = MockStoppableCaptureSource { completion in
            eventOrder.append("captureStopped")
            completion?()
        }
        let cleanResult = CaptureShutdownCoordinator.stop(
            waitTimeout: 1.0,
            activeSources: [cleanSource],
            notifyQueue: notifyQueue,
            restoreAllUSB: { _ in
                eventOrder.append("usbRestored")
                return true
            })
        XCTAssertEqual(
            cleanResult,
            ScreenCaptureStopResult(initiated: true, captureDrained: true, usbRestored: true))
        XCTAssertTrue(cleanResult.isClean)
        XCTAssertEqual(Application.terminationExitCode(for: cleanResult), 0)
        XCTAssertEqual(Application.terminationExitCode(for: blockedCaptureResult), 1)
        XCTAssertEqual(Application.terminationExitCode(for: blockedUSBResult), 1)
        XCTAssertEqual(eventOrder, ["captureStopped", "usbRestored"])

        // Case 4: Capture drain consumes part of the shared deadline budget; USB restore
        // receives ONLY the remaining monotonic deadline (never a second full budget).
        let partialSource = MockStoppableCaptureSource { completion in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
                completion?()
            }
        }
        let releasePartialUSB = DispatchSemaphore(value: 0)
        var observedRemainingAtUSBStart: TimeInterval = .infinity
        let partialUSBEntered = expectation(description: "USB restore started with reduced remaining budget")
        let partialResult = CaptureShutdownCoordinator.stop(
            waitTimeout: 0.45,
            activeSources: [partialSource],
            notifyQueue: notifyQueue,
            restoreAllUSB: { deadlineUptime in
                observedRemainingAtUSBStart = deadlineUptime - ProcessInfo.processInfo.systemUptime
                partialUSBEntered.fulfill()
                releasePartialUSB.wait()
                return true
            })
        wait(for: [partialUSBEntered], timeout: 2.0)
        XCTAssertLessThan(observedRemainingAtUSBStart, 0.42)
        XCTAssertEqual(
            partialResult,
            ScreenCaptureStopResult(initiated: true, captureDrained: true, usbRestored: false))
        releasePartialUSB.signal()
        notifyQueue.sync {}
    }

    func testErrorTrackerPreservesRuntimeErrorAcrossRestartUntilAcceptedFrameArrives() throws {
        let store = ScreenCaptureFrameStore()
        let queue = DispatchQueue(label: "capture-error-tracker-tests.queue")
        let session = MockCaptureRunningSession()
        let lifecycle = CaptureSourceLifecycle(session: session, frames: store, queue: queue)
        let tracker = CaptureSourceErrorTracker()

        let underlying = NSError(
            domain: NSOSStatusErrorDomain,
            code: 560_227_702,
            userInfo: ["AVErrorFourCharCode": "'!dev'"])
        let avError = NSError(
            domain: "AVFoundationErrorDomain",
            code: -11800,
            userInfo: [
                NSLocalizedDescriptionKey: "The operation could not be completed",
                NSLocalizedFailureReasonErrorKey: "An unknown error occurred (560227702)",
                NSUnderlyingErrorKey: underlying,
            ])

        let formatted = tracker.recordRuntimeError(avError, isStopped: lifecycle.isStopped)
        XCTAssertTrue(formatted.contains("560227702"))
        XCTAssertTrue(formatted.contains("'!dev'"))
        XCTAssertEqual(tracker.lastError, formatted)

        // Appending recovery diagnostics preserves the runtime error without duplicating.
        tracker.recordRecoveryError(
            CaptureValeriaRecoveryCoordinator.usbResourceShortageMessage,
            isStopped: lifecycle.isStopped)
        tracker.recordRecoveryError(
            CaptureValeriaRecoveryCoordinator.usbResourceShortageMessage,
            isStopped: lifecycle.isStopped)
        let combined = try XCTUnwrap(tracker.lastError)
        XCTAssertTrue(combined.contains("560227702"))
        XCTAssertTrue(
            combined.contains(CaptureValeriaRecoveryCoordinator.usbResourceShortageMessage))

        // Restarting the session MUST NOT erase `lastError` before an actual frame is accepted!
        XCTAssertTrue(lifecycle.restart())
        queue.sync {}
        XCTAssertEqual(tracker.lastError, combined)

        // A rejected frame on a stopped store MUST NOT clear `lastError`.
        store.stop()
        let rejected = tracker.publishFrameClearingPriorErrors(
            try buffer(width: 8), into: store, receivedAt: 10)
        XCTAssertEqual(rejected, .rejected)
        XCTAssertEqual(tracker.lastError, combined)

        // Resuming and accepting a real frame clears `lastError` immediately.
        store.resume()
        let first = tracker.publishFrameClearingPriorErrors(
            try buffer(width: 8), into: store, receivedAt: 11)
        XCTAssertEqual(first, .firstFrame)
        XCTAssertNil(tracker.lastError)

        // Subsequent runtime error is also cleared by `.subsequentFrame`.
        _ = tracker.recordRuntimeError(avError, isStopped: false)
        XCTAssertNotNil(tracker.lastError)
        let second = tracker.publishFrameClearingPriorErrors(
            try buffer(width: 16), into: store, receivedAt: 12)
        XCTAssertEqual(second, .subsequentFrame)
        XCTAssertNil(tracker.lastError)
    }

    func testErrorRecordedBetweenFramePublishAndClearIsPreservedAndPostStopErrorsAreIgnored() throws {
        let store = ScreenCaptureFrameStore()
        let tracker = CaptureSourceErrorTracker()

        let oldError = NSError(
            domain: "AVFoundationErrorDomain",
            code: -11800,
            userInfo: [NSLocalizedDescriptionKey: "Initial capture error"])
        let concurrentError = NSError(
            domain: "AVFoundationErrorDomain",
            code: -11819,
            userInfo: [NSLocalizedDescriptionKey: "Media services were reset"])

        _ = tracker.recordRuntimeError(oldError, isStopped: false)
        XCTAssertEqual(tracker.lastError, "Initial capture error")

        // 1. R6-P2-03 counterexample: Frame 1 is accepted by `store.publishOutcome`, and BEFORE
        // `clearOnAcceptedFrame` runs, a newer runtime error is recorded. The stale frame outcome
        // MUST NOT erase the newer runtime error!
        let first = tracker.publishFrameClearingPriorErrors(
            try buffer(width: 8),
            into: store,
            receivedAt: 1,
            beforeClearHook: {
                _ = tracker.recordRuntimeError(concurrentError, isStopped: false)
            })
        XCTAssertEqual(first, .firstFrame)
        XCTAssertEqual(
            tracker.lastError,
            "Media services were reset",
            "an error recorded after frame acceptance began must not be wiped by that older frame")

        // 2. Same barrier with a newly appended recovery diagnostic: Frame 2's pre-error revision
        // must not erase the newly recorded recovery error either.
        let second = tracker.publishFrameClearingPriorErrors(
            try buffer(width: 8),
            into: store,
            receivedAt: 2,
            beforeClearHook: {
                tracker.recordRecoveryError(
                    CaptureValeriaRecoveryCoordinator.usbResourceShortageMessage,
                    isStopped: false)
            })
        XCTAssertEqual(second, .subsequentFrame)
        let preservedCombined = try XCTUnwrap(tracker.lastError)
        XCTAssertTrue(preservedCombined.contains("Media services were reset"))
        XCTAssertTrue(
            preservedCombined.contains(CaptureValeriaRecoveryCoordinator.usbResourceShortageMessage))

        // 3. Once a subsequent frame (Frame 3) begins and is accepted AFTER the error with no
        // newer error intervening, `lastError` is cleared.
        let third = tracker.publishFrameClearingPriorErrors(
            try buffer(width: 16),
            into: store,
            receivedAt: 3)
        XCTAssertEqual(third, .subsequentFrame)
        XCTAssertNil(tracker.lastError)

        // 4. Stop vs error-recording interleaving: if an observer checked `!lifecycle.isStopped`
        // (`false`) just before `stop()` ran `errorTracker.markStopped()`, late post-stop writes
        // must not mutate `lastError`.
        tracker.markStopped()
        _ = tracker.recordRuntimeError(concurrentError, isStopped: false)
        tracker.recordRecoveryError("late recovery error", isStopped: false)
        XCTAssertNil(tracker.lastError)
    }

    func testStartupReconciliationGateBlocksDiscoveryUntilSerialQueueFinishesCleanly() {
        var gate = CaptureStartupReconciliationGate()

        // 1. Fast path: empty persisted ledger -> immediately ready without async reconciliation.
        XCTAssertFalse(gate.beginStart(generation: 1, hasPendingSwitches: false))
        XCTAssertEqual(gate.phase, .ready(generation: 1))
        XCTAssertTrue(gate.permitsCaptureDiscovery(generation: 1))
        XCTAssertEqual(gate.actionForPeriodicTick(generation: 1), .runCaptureRefresh)

        // 2. Crash-handoff path: blocked/in-flight reconciliation withholds capture discovery
        // and ignores periodic ticks (never stacking concurrent retries).
        XCTAssertTrue(gate.beginStart(generation: 2, hasPendingSwitches: true))
        XCTAssertEqual(gate.phase, .reconciling(generation: 2))
        XCTAssertFalse(gate.permitsCaptureDiscovery(generation: 2))
        XCTAssertEqual(gate.actionForPeriodicTick(generation: 2), .wait)

        // Stale completion from an older generation is ignored.
        XCTAssertEqual(gate.completeReconciliation(generation: 1, clean: true), .ignoredStale)
        XCTAssertFalse(gate.permitsCaptureDiscovery(generation: 2))

        // 3. Failed/timed-out reconciliation attempt -> transitions to `.unresolved`,
        // still blocks capture discovery, and schedules exactly one serial retry on tick.
        XCTAssertEqual(gate.completeReconciliation(generation: 2, clean: false), .remainedUnresolved)
        XCTAssertEqual(gate.phase, .unresolved(generation: 2))
        XCTAssertFalse(gate.permitsCaptureDiscovery(generation: 2))
        XCTAssertEqual(gate.actionForPeriodicTick(generation: 2), .retryReconciliation)
        XCTAssertEqual(gate.phase, .reconciling(generation: 2))
        XCTAssertEqual(gate.actionForPeriodicTick(generation: 2), .wait)

        // 4. Subsequent clean completion transitions to `.ready` and unlocks capture discovery.
        XCTAssertEqual(gate.completeReconciliation(generation: 2, clean: true), .becameReady)
        XCTAssertEqual(gate.phase, .ready(generation: 2))
        XCTAssertTrue(gate.permitsCaptureDiscovery(generation: 2))
        XCTAssertEqual(gate.actionForPeriodicTick(generation: 2), .runCaptureRefresh)

        // 5. Stop resets the gate so late callbacks from a stopped generation are ignored.
        _ = gate.beginStart(generation: 3, hasPendingSwitches: true)
        gate.reset()
        XCTAssertEqual(gate.phase, .idle)
        XCTAssertEqual(gate.completeReconciliation(generation: 3, clean: true), .ignoredStale)
        XCTAssertFalse(gate.permitsCaptureDiscovery(generation: 3))
    }
}

private final class MockStoppableCaptureSource: StoppableCaptureSource {
    private let handler: (((() -> Void)?) -> Void)

    init(handler: @escaping (((() -> Void)?) -> Void)) {
        self.handler = handler
    }

    func stop(completion: (() -> Void)?) {
        handler(completion)
    }
}

private final class MockCaptureRunningSession: CaptureRunningSession {
    private let lock = NSLock()
    private var running = false
    private var starts = 0
    private var stops = 0
    private let onStart: (() -> Void)?

    init(onStart: (() -> Void)? = nil) {
        self.onStart = onStart
    }

    var isRunning: Bool { lock.withLock { running } }
    var startCount: Int { lock.withLock { starts } }
    var stopCount: Int { lock.withLock { stops } }

    func startRunning() {
        onStart?()
        lock.withLock {
            starts += 1
            running = true
        }
    }

    func stopRunning() {
        lock.withLock {
            stops += 1
            running = false
        }
    }
}
