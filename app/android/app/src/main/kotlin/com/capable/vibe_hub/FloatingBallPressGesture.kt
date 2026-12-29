package com.capable.vibe_hub

/**
 * Pure gesture state machine separating tap, drag, and stationary long-press
 * (Jarvis push-to-talk) on the floating ball.
 *
 * Adapted from Capclip's FloatingBallPressGesture with an extra activation delay:
 * - Release before [tapWindowMs] without dragging -> TAP (toggle panel)
 * - Move past touch slop before hold activates -> DRAG (move & edge-snap; cancels hold)
 * - Hold stationary from [tapWindowMs] to [holdActivationMs] -> RING FILLING
 *   - Releasing in this window cancels cleanly WITHOUT falling back to a tap.
 * - Hold stationary past [holdActivationMs] -> HOLD ACTIVE (Jarvis push-to-talk)
 *   - Dragging is locked out; sliding up past cancel threshold cancels send.
 */
class FloatingBallPressGesture(
    val tapWindowMs: Long = 180L,
    holdActivationMs: Long = 520L,
) {
    private var _holdActivationMs: Long = holdActivationMs.coerceAtLeast(tapWindowMs + 1L)
    var holdActivationMs: Long
        get() = _holdActivationMs
        set(value) {
            _holdActivationMs = value.coerceAtLeast(tapWindowMs + 1L)
        }
    enum class State {
        IDLE,
        WAITING,
        RING_VISIBLE,
        HOLD_ACTIVE,
        DRAGGING,
    }

    var state: State = State.IDLE
        private set

    private var startedAtMs: Long = 0L

    fun onDown(nowMs: Long) {
        startedAtMs = nowMs
        state = State.WAITING
    }

    /** Returns true if a drag started and the hold timer should be cancelled. */
    fun onMovePastSlop(): Boolean {
        return when (state) {
            State.WAITING, State.RING_VISIBLE -> {
                state = State.DRAGGING
                true
            }
            State.HOLD_ACTIVE -> false // Drag is locked once Jarvis PTT activates
            else -> false
        }
    }

    /** Call at [tapWindowMs] after down. Returns true when ring should appear. */
    fun onRingTick(nowMs: Long): Boolean {
        if (state != State.WAITING) return false
        if (nowMs - startedAtMs < tapWindowMs) return false
        state = State.RING_VISIBLE
        return true
    }

    /** Call at [holdActivationMs] after down. Returns true when Jarvis PTT starts. */
    fun onHoldTick(nowMs: Long): Boolean {
        if (state != State.WAITING && state != State.RING_VISIBLE) return false
        if (nowMs - startedAtMs < holdActivationMs) return false
        state = State.HOLD_ACTIVE
        return true
    }

    /** Progress ratio in [0f, 1f] while filling the hold ring. */
    fun ringProgress(nowMs: Long): Float {
        if (state == State.HOLD_ACTIVE) return 1f
        if (state != State.RING_VISIBLE) return 0f
        val span = (holdActivationMs - tapWindowMs).coerceAtLeast(1L)
        return ((nowMs - startedAtMs - tapWindowMs).toFloat() / span.toFloat()).coerceIn(0f, 1f)
    }

    enum class ReleaseAction {
        TAP,
        DRAG_END,
        HOLD_COMMIT,
        HOLD_CANCEL,
        NONE,
    }

    fun onUp(nowMs: Long, cancelledBySlide: Boolean = false): ReleaseAction {
        val action = when (state) {
            // Treat WAITING as TAP even if main-thread jank delayed ringShowRunnable.
            State.WAITING -> ReleaseAction.TAP
            State.RING_VISIBLE -> ReleaseAction.NONE // Never fall back to tap after ring appeared
            State.HOLD_ACTIVE -> if (cancelledBySlide) ReleaseAction.HOLD_CANCEL else ReleaseAction.HOLD_COMMIT
            State.DRAGGING -> ReleaseAction.DRAG_END
            State.IDLE -> ReleaseAction.NONE
        }
        reset()
        return action
    }

    fun reset() {
        state = State.IDLE
        startedAtMs = 0L
    }
}
