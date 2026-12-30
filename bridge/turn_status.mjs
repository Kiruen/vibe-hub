export function isInterruptedTurn(status) {
  return status === 'interrupted' || status === 'cancelled' || status === 'canceled';
}

// An accepted interrupt can be visible on the live connection before the
// history writer catches up. It must never mask a different, newer turn.
export function requestedTurnStatus(control, turnId, status) {
  if (!control) return null;
  if (turnId === control.turnId && (status === 'completed' || status === 'failed')) {
    return null;
  }
  if (!turnId || turnId === control.turnId || turnId === control.previousTurnId) {
    return control.status;
  }
  return null;
}
