import sinon from 'sinon';
import { initialize } from '../../../app/javascript/packs/veteran-status-revoke-modal';

describe('veteran-status-revoke-modal', () => {
  function buildPage() {
    document.body.innerHTML = `
      <a id="veteran-status-revoke-trigger" href="/account/veteran_status/revoke">Remove</a>
      <lg-modal class="veteran-status-revoke-modal"><dialog></dialog></lg-modal>
    `;
    const trigger = document.querySelector<HTMLAnchorElement>('a')!;
    const modal = document.querySelector('lg-modal')!;
    const dialog = modal.querySelector('dialog')!;
    const show = sinon.spy();
    Object.assign(modal, { show });
    Object.assign(dialog, { showModal: sinon.spy() });
    return { trigger, modal, dialog, show };
  }

  function click(trigger: HTMLElement, options: MouseEventInit = {}) {
    const event = new MouseEvent('click', { cancelable: true, button: 0, ...options });
    let defaultPrevented = false;
    trigger.addEventListener(
      'click',
      (clickEvent) => {
        defaultPrevented = clickEvent.defaultPrevented;
        clickEvent.preventDefault(); // Suppress jsdom navigation after observing the pack.
      },
      { once: true },
    );
    trigger.dispatchEvent(event);
    return { defaultPrevented };
  }

  it('opens the dialog instead of navigating, with ARIA targeting the actual dialog', () => {
    const { trigger, dialog, show } = buildPage();
    initialize();
    expect(trigger.getAttribute('aria-haspopup')).to.equal('dialog');
    expect(trigger.getAttribute('aria-controls')).to.equal(dialog.id);
    expect(dialog.id).not.to.equal('');
    expect(click(trigger).defaultPrevented).to.be.true();
    expect(show).to.have.been.calledOnce();
    expect(trigger.hasAttribute('aria-expanded')).to.be.false();
    expect(trigger.hasAttribute('data-nds-modal-open')).to.be.false();
  });

  it('preserves an existing NDS dialog id', () => {
    const { trigger, dialog } = buildPage();
    dialog.id = 'existing-dialog';
    initialize();
    expect(trigger.getAttribute('aria-controls')).to.equal('existing-dialog');
  });

  [
    { ctrlKey: true },
    { metaKey: true },
    { shiftKey: true },
    { altKey: true },
    { button: 1 },
  ].forEach((options) => {
    it(`preserves modified clicks: ${JSON.stringify(options)}`, () => {
      const { trigger, show } = buildPage();
      initialize();
      expect(click(trigger, options).defaultPrevented).to.be.false();
      expect(show).not.to.have.been.called();
    });
  });

  ['show', 'showModal'].forEach((missing) => {
    it(`leaves the real GET link untouched without ${missing}`, () => {
      const { trigger, modal, dialog } = buildPage();
      Object.assign(missing === 'show' ? modal : dialog, { [missing]: undefined });
      initialize();
      expect(click(trigger).defaultPrevented).to.be.false();
      expect(trigger.getAttribute('href')).to.equal('/account/veteran_status/revoke');
      expect(trigger.hasAttribute('aria-haspopup')).to.be.false();
      expect(trigger.hasAttribute('aria-controls')).to.be.false();
    });
  });

  it('does nothing without the card', () => {
    document.body.innerHTML = '';
    expect(() => initialize()).not.to.throw();
  });
});
