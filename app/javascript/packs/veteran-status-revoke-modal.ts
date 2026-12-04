import type { ModalElement } from '@18f/identity-modal';

// Enhance a real GET confirmation link, so a missing pack or unsupported browser stays safe.
export function initialize() {
  const trigger = document.getElementById('veteran-status-revoke-trigger');
  const modal = document.querySelector<ModalElement>('lg-modal.veteran-status-revoke-modal');
  const dialog = modal?.querySelector<HTMLDialogElement>(':scope > dialog');
  if (!trigger || typeof modal?.show !== 'function' || typeof dialog?.showModal !== 'function') {
    return;
  }

  dialog.id ||= 'veteran-status-revoke-dialog';
  trigger.setAttribute('aria-controls', dialog.id);
  trigger.setAttribute('aria-haspopup', 'dialog');
  trigger.addEventListener('click', (event) => {
    if (event.button !== 0 || event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) {
      return;
    }

    modal.show();
    event.preventDefault();
  });
}

if (process.env.NODE_ENV !== 'test') {
  initialize();
}
