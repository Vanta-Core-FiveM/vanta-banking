// vanta-banking page: the bank (accounts, transfers, cards, bills, loans) and the ATM.
// Every request goes to the server through the client; the server checks it and answers.
(() => {
    const IN_GAME = typeof window.GetParentResourceName === 'function';
    const $ = (s) => document.querySelector(s);
    const esc = (t) => String(t ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const money = (n) => (n < 0 ? '−$' : '$') + Math.abs(Math.round(n || 0)).toLocaleString('en-US');
    const when = (ms) => (ms ? new Date(ms).toLocaleString([], { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' }) : '');
    const TYPE_LABEL = { checking: 'Checking', savings: 'Savings', shared: 'Shared', job: 'Business', gang: 'Gang' };
    const ROLE_LABEL = { view: 'View', deposit: 'Deposit', withdraw: 'Withdraw', manage: 'Manage' };

    const post = (event, data) =>
        IN_GAME
            ? fetch(`https://${GetParentResourceName()}/${event}`, { method: 'POST', body: JSON.stringify(data || {}) })
                .then((r) => r.json())
                .catch(() => ({ error: 'error', message: 'Something went wrong' }))
            : Promise.resolve(window.BankPreview(event, data || {}));
    const act = (action, data) => post('action', { action, data });

    let toastTimer;
    function toast(text, ok) {
        const el = $('#toast');
        el.textContent = text;
        el.className = `bank-toast ${ok ? 'ok' : 'err'}`;
        clearTimeout(toastTimer);
        toastTimer = setTimeout(() => el.classList.add('is-hidden'), 3200);
    }
    const done = (res, okText) => {
        if (!res || res.error) {
            toast((res && res.message) || 'Something went wrong', false);
            return false;
        }
        if (okText) toast(okText, true);
        return true;
    };

    // ══ Bank ══════════════════════════════════════════════════════════════
    const bank = { view: 'accounts', overview: null, account: null, detail: null, cards: null, bills: null, loans: null, opening: false };
    const NAV = [
        ['accounts', 'Accounts', 'bank'], ['transfer', 'Transfer', 'swap'], ['cards', 'Cards', 'card'],
        ['bills', 'Bills', 'receipt'], ['loans', 'Loans & credit', 'trend'],
    ];

    const accounts = () => (bank.overview && bank.overview.accounts) || [];
    const accountOptions = (need, selected) => accounts()
        .filter((a) => !need || ({ view: 1, deposit: 2, withdraw: 3, manage: 4 }[a.role] >= { view: 1, deposit: 2, withdraw: 3, manage: 4 }[need]))
        .map((a) => `<option value="${esc(a.ref)}" ${String(a.ref) === String(selected) ? 'selected' : ''}>${esc(a.label)} · ${money(a.balance)}</option>`)
        .join('');

    async function refresh() {
        const ov = await post('overview');
        if (ov && !ov.error) bank.overview = ov;
        side();
        render();
    }

    function side() {
        const ov = bank.overview || {};
        $('#brandIcon').innerHTML = icon('bank');
        $('#who').textContent = ov.name || '';
        $('#cash').textContent = money(ov.cash);
        $('#nav').innerHTML = NAV.map(([id, label, ic]) => `
            <button type="button" class="${bank.view === id || (id === 'accounts' && bank.view === 'account') ? 'is-active' : ''}" data-nav="${id}">
                ${icon(ic)}${label}${id === 'bills' && ov.unpaid ? `<span class="badge">${ov.unpaid}</span>` : ''}
            </button>`).join('');
    }

    function render() {
        const main = $('#main');
        const view = VIEWS[bank.view] || VIEWS.accounts;
        main.innerHTML = view();
        if (view.after) view.after();
    }

    function go(view) {
        bank.view = view;
        side();
        render();
        if (view === 'cards' && !bank.cards) act('Cards').then((r) => { bank.cards = r.cards || []; render(); });
        if (view === 'bills') act('Invoices').then((r) => { bank.bills = r; render(); });
        if (view === 'loans') act('Loans').then((r) => { bank.loans = r; render(); });
    }

    async function openAccount(ref) {
        bank.account = ref;
        bank.detail = null;
        go('account');
        const r = await act('Statements', { account: ref });
        bank.detail = r && !r.error ? r : { statements: [] };
        render();
    }

    // ── views ──
    const VIEWS = {};

    VIEWS.accounts = () => {
        const ov = bank.overview || {};
        return `
            <h1>Accounts</h1>
            <p class="sub">Your accounts and the business accounts you can use</p>
            <div class="acct-grid">
                ${accounts().map((a) => `
                    <button type="button" class="acct ${a.type === 'checking' ? 'is-checking' : ''}" data-open="${esc(a.ref)}">
                        <small>${esc(TYPE_LABEL[a.type] || a.type)}</small>
                        <span>${esc(a.label)}</span>
                        <strong>${money(a.balance)}</strong>
                        <span class="num">${esc(a.number || '')}</span>
                        ${a.type !== 'checking' && a.role !== 'manage' ? `<span class="tag">${esc(ROLE_LABEL[a.role])}</span>` : ''}
                        ${a.frozen ? '<span class="tag">Frozen</span>' : ''}
                    </button>`).join('')}
                <button type="button" class="acct-new" data-act="toggleOpen">${icon('plus')}Open an account</button>
            </div>
            ${bank.opening ? `
            <div class="section">
                <h3>Open an account</h3>
                <form class="form" data-form="open">
                    <label class="field"><span>Type</span><select name="kind"><option value="savings">Savings (${ov.limits ? ov.limits.savingsRate : ''}% interest)</option><option value="shared">Shared</option></select></label>
                    <label class="field"><span>Name</span><input autocomplete="off" name="label" maxlength="30" placeholder="e.g. Rainy day" /></label>
                    <label class="field"><span>Opening deposit (from checking)</span><input autocomplete="off" name="amount" inputmode="numeric" placeholder="0" /></label>
                    <button class="btn primary" type="submit">Open</button>
                </form>
            </div>` : ''}`;
    };

    VIEWS.account = () => {
        const a = accounts().find((x) => String(x.ref) === String(bank.account));
        if (!a) return VIEWS.accounts();
        const d = bank.detail;
        const canDeposit = ['deposit', 'withdraw', 'manage'].includes(a.role);
        const canWithdraw = ['withdraw', 'manage'].includes(a.role);
        const own = a.type !== 'checking' && a.owned;
        return `
            <button type="button" class="btn small" data-nav="accounts">‹ Accounts</button>
            <h1 style="margin-top:12px">${esc(a.label)}</h1>
            <p class="sub">${esc(TYPE_LABEL[a.type])} · ${esc(a.number || '')} · ${money(a.balance)}</p>
            <form class="form" data-form="cash">
                <label class="field"><span>Amount</span><input autocomplete="off" name="amount" inputmode="numeric" placeholder="0" /></label>
                ${canDeposit ? '<button class="btn primary" type="submit" name="op" value="Deposit">Deposit cash</button>' : ''}
                ${canWithdraw ? '<button class="btn" type="submit" name="op" value="Withdraw">Withdraw cash</button>' : ''}
            </form>
            ${own ? `
            <div class="row-actions">
                <form class="form" data-form="rename" style="flex:1"><label class="field"><span>Rename</span><input autocomplete="off" name="label" maxlength="30" value="${esc(a.label)}" /></label><button class="btn" type="submit">Save</button></form>
                <button class="btn danger" data-act="close" style="align-self:end">Close account</button>
            </div>` : ''}
            ${d && d.members ? `
            <div class="section">
                <h3>Members</h3>
                <div class="list">
                    ${d.members.map((m) => `
                        <div class="item"><div><strong>${esc(m.name)}</strong><small>${esc(ROLE_LABEL[m.role])}${m.limit ? ` · up to ${money(m.limit)} a day` : ''}</small></div>
                        <div class="right"><button class="btn small danger" data-remove-member="${esc(m.citizenid)}">Remove</button></div></div>`).join('') || '<div class="empty">No members yet</div>'}
                </div>
                <form class="form" data-form="member" style="margin-top:10px">
                    <label class="field"><span>Player ID, phone or citizen ID</span><input autocomplete="off" name="player" /></label>
                    <label class="field"><span>Access</span><select name="role">${Object.entries(ROLE_LABEL).map(([k, v]) => `<option value="${k}">${v}</option>`).join('')}</select></label>
                    <label class="field"><span>Daily limit (0 = none)</span><input autocomplete="off" name="limit" inputmode="numeric" value="0" /></label>
                    <button class="btn" type="submit">Add / update</button>
                </form>
            </div>` : ''}
            <div class="section">
                <h3>Activity</h3>
                <div class="list">
                    ${d ? (d.statements || []).map((s) => `
                        <div class="item"><div><strong>${esc(s.reason)}</strong><small>${when(s.at)}${s.actor_name ? ` · ${esc(s.actor_name)}` : ''}</small></div>
                        <div class="right"><span class="amount ${s.amount < 0 ? 'neg' : 'pos'}">${money(s.amount)}</span></div></div>`).join('') || '<div class="empty">No activity yet</div>'
                        : '<div class="empty">Loading…</div>'}
                </div>
            </div>`;
    };

    VIEWS.transfer = () => `
        <h1>Transfer</h1>
        <p class="sub">Between your accounts, or to anyone by account number or phone number</p>
        <form class="form" data-form="transfer">
            <label class="field"><span>From</span><select name="from">${accountOptions('withdraw')}</select></label>
            <label class="field"><span>To one of yours</span><select name="toOwn"><option value="">Someone else…</option>${accountOptions('deposit')}</select></label>
            <label class="field"><span>Account or phone number</span><input autocomplete="off" name="to" placeholder="VB12345678 / US0… / 5551234567" /></label>
            <label class="field"><span>Amount</span><input autocomplete="off" name="amount" inputmode="numeric" placeholder="0" /></label>
            <label class="field"><span>Reference</span><input autocomplete="off" name="reason" maxlength="80" placeholder="What it's for" /></label>
            <button class="btn primary" type="submit">Send</button>
        </form>`;

    VIEWS.cards = () => {
        const ov = bank.overview || {};
        const own = accounts().filter((a) => a.type === 'checking' || (a.owned && (a.type === 'savings' || a.type === 'shared')));
        return `
            <h1>Cards</h1>
            <p class="sub">Debit cards work at ATMs with your PIN. Freeze one straight away if it's lost or stolen.</p>
            <div class="list">
                ${bank.cards ? bank.cards.map((c) => `
                    <div class="item"><div><strong>•••• ${esc(c.last4)}</strong><small>${esc(c.account)}</small></div>
                    <div class="right">
                        ${c.frozen ? '<span class="pill red">Frozen</span>' : '<span class="pill green">Active</span>'}
                        <button class="btn small" data-freeze="${c.id}" data-frozen="${c.frozen ? 0 : 1}">${c.frozen ? 'Unfreeze' : 'Freeze'}</button>
                        <button class="btn small" data-pin="${c.id}">New PIN</button>
                    </div></div>`).join('') || '<div class="empty">No cards yet</div>' : '<div class="empty">Loading…</div>'}
            </div>
            <div class="section">
                <h3>Order a card (${money(ov.limits ? ov.limits.cardFee : 0)})</h3>
                <form class="form" data-form="card">
                    <label class="field"><span>Account</span><select name="account">${own.map((a) => `<option value="${esc(a.ref)}">${esc(a.label)}</option>`).join('')}</select></label>
                    <label class="field"><span>PIN (4 digits)</span><input name="pin" type="password" autocomplete="new-password" inputmode="numeric" maxlength="4" /></label>
                    <label class="field"><span>Repeat PIN</span><input name="pin2" type="password" autocomplete="new-password" inputmode="numeric" maxlength="4" /></label>
                    <button class="btn primary" type="submit">Order card</button>
                </form>
            </div>`;
    };

    VIEWS.bills = () => {
        const b = bank.bills;
        if (!b) return '<h1>Bills</h1><div class="empty">Loading…</div>';
        const status = (i) => i.status === 'paid' ? '<span class="pill green">Paid</span>' : i.status === 'cancelled' ? '<span class="pill">Cancelled</span>' : i.late ? '<span class="pill red">Overdue</span>' : '<span class="pill blue">Due</span>';
        return `
            <h1>Bills</h1>
            <p class="sub">Invoices and fines sent to you. Paying late costs a fee and credit score.</p>
            <div class="list">
                ${(b.invoices || []).map((i) => `
                    <div class="item"><div><strong>${esc(i.sender_name)} · ${esc(i.reason)}</strong><small>${i.kind === 'fine' ? 'Fine' : 'Invoice'} · ${when(i.at)}${i.status === 'unpaid' ? ` · due ${when(i.due)}` : ''}</small></div>
                    <div class="right"><span class="amount">${money(i.amount)}</span>${status(i)}
                        ${i.status === 'unpaid' ? `<select class="pay-from" data-from-for="${i.id}" style="height:30px;border-radius:8px;background:rgba(255,255,255,.06);color:inherit;border:0">${accountOptions('withdraw')}</select><button class="btn small primary" data-pay="${i.id}">Pay</button>` : ''}
                    </div></div>`).join('') || '<div class="empty">No bills</div>'}
            </div>
            ${(b.sent || []).length ? `
            <div class="section">
                <h3>Sent by your business (unpaid)</h3>
                <div class="list">
                    ${b.sent.map((i) => `<div class="item"><div><strong>${esc(i.reason)}</strong><small>${when(i.at)}</small></div>
                        <div class="right"><span class="amount">${money(i.amount)}</span><button class="btn small danger" data-cancel="${i.id}">Cancel</button></div></div>`).join('')}
                </div>
            </div>` : ''}`;
    };

    VIEWS.loans = () => {
        const l = bank.loans;
        if (!l) return '<h1>Loans & credit</h1><div class="empty">Loading…</div>';
        const pct = Math.round(((l.score - l.min) / (l.max - l.min)) * 100);
        const tone = l.score >= 700 ? '#4ade80' : l.score >= 580 ? '#facc15' : '#f87171';
        const loan = l.loan;
        return `
            <h1>Loans & credit</h1>
            <p class="sub">Your credit score goes up when you pay on time and down when you don't</p>
            <div class="score">
                <div class="score__ring" style="--p:${pct};--tone:${tone}"><div>${l.score}</div></div>
                <div><strong>Credit score</strong><p>${l.min}–${l.max}</p>
                ${l.offer ? `<p>You can borrow up to <strong>${money(l.offer.max)}</strong> at ${l.offer.rate}% total interest, repaid in ${l.offer.installments} payments (one every ${l.offer.every} min).</p>` : '<p>Your score is too low for a loan right now.</p>'}</div>
            </div>
            ${loan ? `
            <div class="section">
                <h3>Your loan</h3>
                <div class="item"><div><strong>${money(loan.owed)} left of ${money(loan.principal)}</strong>
                    <small>${money(loan.installment)} per payment · next ${when(loan.due)}${loan.missed ? ` · ${loan.missed} missed` : ''}</small></div>
                    <div class="right">${loan.status === 'defaulted' ? '<span class="pill red">Defaulted</span>' : '<span class="pill blue">Active</span>'}</div></div>
                <form class="form" data-form="repay" style="margin-top:10px">
                    <label class="field"><span>Pay off (from checking)</span><input autocomplete="off" name="amount" inputmode="numeric" value="${loan.owed}" /></label>
                    <button class="btn primary" type="submit">Repay</button>
                </form>
            </div>` : l.offer ? `
            <div class="section">
                <h3>Take a loan</h3>
                <form class="form" data-form="loan">
                    <label class="field"><span>Amount (up to ${money(l.offer.max)})</span><input autocomplete="off" name="amount" inputmode="numeric" placeholder="0" /></label>
                    <button class="btn primary" type="submit">Borrow</button>
                </form>
            </div>` : ''}`;
    };

    // ── bank events ──
    $('#bank').addEventListener('click', async (e) => {
        const t = e.target.closest('[data-nav],[data-open],[data-act],[data-freeze],[data-pin],[data-pay],[data-cancel],[data-remove-member],[data-close]');
        if (!t) return;
        if (t.dataset.close !== undefined) return post('close');
        if (t.dataset.nav) return go(t.dataset.nav);
        if (t.dataset.open) return openAccount(t.dataset.open);
        if (t.dataset.act === 'toggleOpen') { bank.opening = !bank.opening; return render(); }
        if (t.dataset.act === 'close') {
            if (done(await act('Close', { account: bank.account }), 'Account closed')) { await refresh(); go('accounts'); }
            return;
        }
        if (t.dataset.freeze) {
            if (done(await act('FreezeCard', { card: Number(t.dataset.freeze), frozen: t.dataset.frozen === '1' }), t.dataset.frozen === '1' ? 'Card frozen' : 'Card unfrozen')) {
                bank.cards = null;
                go('cards');
            }
            return;
        }
        if (t.dataset.pin) {
            const pin = window.prompt('New 4-digit PIN');
            if (pin && done(await act('ChangePin', { card: Number(t.dataset.pin), pin }), 'PIN changed')) go('cards');
            return;
        }
        if (t.dataset.pay) {
            const from = document.querySelector(`[data-from-for="${t.dataset.pay}"]`);
            if (done(await act('PayInvoice', { invoice: Number(t.dataset.pay), from: from ? from.value : 'checking' }), 'Bill paid')) { await refresh(); go('bills'); }
            return;
        }
        if (t.dataset.cancel) {
            if (done(await act('CancelInvoice', { invoice: Number(t.dataset.cancel) }), 'Bill cancelled')) go('bills');
            return;
        }
        if (t.dataset.removeMember) {
            if (done(await act('RemoveMember', { account: bank.account, citizenid: t.dataset.removeMember }), 'Member removed')) openAccount(bank.account);
        }
    });

    $('#bank').addEventListener('submit', async (e) => {
        e.preventDefault();
        const form = e.target;
        const f = Object.fromEntries(new FormData(form).entries());
        const kind = form.dataset.form;
        let res;
        if (kind === 'open') {
            res = await act('OpenAccount', { kind: f.kind, label: f.label, amount: f.amount });
            if (done(res, 'Account opened')) { bank.opening = false; await refresh(); }
        } else if (kind === 'cash') {
            const op = e.submitter ? e.submitter.value : 'Deposit';
            res = await act(op, { account: bank.account, amount: f.amount });
            if (done(res, op === 'Deposit' ? 'Deposited' : 'Withdrawn')) { await refresh(); openAccount(bank.account); }
        } else if (kind === 'rename') {
            if (done(await act('Rename', { account: bank.account, label: f.label }), 'Renamed')) await refresh();
        } else if (kind === 'member') {
            if (done(await act('SetMember', { account: bank.account, player: f.player, role: f.role, limit: f.limit }), 'Member saved')) openAccount(bank.account);
        } else if (kind === 'transfer') {
            const data = { from: f.from, amount: f.amount, reason: f.reason };
            if (f.toOwn) data.toOwn = f.toOwn; else data.to = f.to;
            if (done(await act('Transfer', data), 'Sent')) { form.reset(); await refresh(); }
        } else if (kind === 'card') {
            if (f.pin !== f.pin2) return toast("The PINs don't match", false);
            if (done(await act('OrderCard', { account: f.account, pin: f.pin }), 'Card ordered: check your pockets')) { bank.cards = null; await refresh(); go('cards'); }
        } else if (kind === 'loan') {
            if (done(await act('TakeLoan', { amount: f.amount }), 'Loan paid into checking')) { await refresh(); go('loans'); }
        } else if (kind === 'repay') {
            if (done(await act('RepayLoan', { amount: f.amount }), 'Payment made')) { await refresh(); go('loans'); }
        }
    });

    // ══ ATM ═══════════════════════════════════════════════════════════════
    const atm = { cards: [], step: 'cards', slot: null, pin: '', summary: null };

    function atmRender() {
        const body = $('#atmBody');
        const head = `<div class="atm__head"><strong>${icon('card')}ATM</strong><button class="btn small" data-atm="close">Exit</button></div>`;
        if (atm.step === 'cards') {
            body.innerHTML = head + '<p class="sub" style="color:var(--v-text-3);margin:0 0 10px">Choose a card</p>' + atm.cards.map((c) => `
                <button class="atm__card" data-card="${c.slot}">${icon('card')}<div><strong>•••• ${esc(c.last4)}</strong><br><small style="color:var(--v-text-3)">${esc(c.holder)} · ${esc(c.account)}</small></div></button>`).join('');
        } else if (atm.step === 'pin') {
            body.innerHTML = head + `
                <p style="text-align:center;margin:0;color:var(--v-text-2)">Enter your PIN</p>
                <div class="pin-dots">${[0, 1, 2, 3].map((i) => `<i class="${i < atm.pin.length ? 'on' : ''}"></i>`).join('')}</div>
                <div class="pin-pad">${['1', '2', '3', '4', '5', '6', '7', '8', '9', 'C', '0', 'OK'].map((k) => `<button data-key="${k}" class="${k === 'OK' ? 'ok' : ''}">${k}</button>`).join('')}</div>`;
        } else {
            const s = atm.summary;
            body.innerHTML = head + `
                <div class="atm__balance"><small>Available</small><strong>${money(s.balance)}</strong></div>
                <div class="atm__quick">${(s.quick || []).map((n) => `<button class="btn" data-withdraw="${n}">${money(n)}</button>`).join('')}<button class="btn" data-atm="other">Other…</button></div>
                <form class="form" data-atm-form style="grid-template-columns:1fr auto auto">
                    <label class="field"><span>Amount</span><input autocomplete="off" name="amount" inputmode="numeric" placeholder="0" /></label>
                    <button class="btn primary" type="submit" value="withdraw">Withdraw</button>
                    <button class="btn" type="submit" value="deposit">Deposit</button>
                </form>
                <div class="atm__note">Today: ${money(s.daily)} of ${money(s.limit)} · ${money(s.fee)} fee per withdrawal</div>
                <div class="section"><h3>Recent</h3><div class="list">${(s.history || []).map((h) => `
                    <div class="item"><div><strong>${esc(h.reason)}</strong><small>${when(h.at)}</small></div><span class="amount ${h.amount < 0 ? 'neg' : 'pos'}">${money(h.amount)}</span></div>`).join('') || '<div class="empty">Nothing yet</div>'}</div></div>`;
        }
    }

    $('#atm').addEventListener('click', async (e) => {
        const t = e.target.closest('[data-atm],[data-card],[data-key],[data-withdraw]');
        if (!t) return;
        if (t.dataset.atm === 'close') return post('close');
        if (t.dataset.atm === 'other') return $('#atmBody input[name=amount]')?.focus();
        if (t.dataset.card) { atm.slot = Number(t.dataset.card); atm.pin = ''; atm.step = 'pin'; return atmRender(); }
        if (t.dataset.key) {
            const k = t.dataset.key;
            if (k === 'C') atm.pin = '';
            else if (k === 'OK') {
                if (atm.pin.length !== 4) return;
                const res = await post('atmLogin', { slot: atm.slot, pin: atm.pin });
                atm.pin = '';
                if (!done(res)) { if (res && /frozen/.test(res.error)) { atm.step = 'cards'; } return atmRender(); }
                atm.summary = res;
                atm.step = 'menu';
            } else if (atm.pin.length < 4) atm.pin += k;
            return atmRender();
        }
        if (t.dataset.withdraw) {
            const res = await post('atmWithdraw', { amount: Number(t.dataset.withdraw) });
            if (done(res, `Took out ${money(Number(t.dataset.withdraw))}`)) { atm.summary = res; atmRender(); }
        }
    });

    $('#atm').addEventListener('submit', async (e) => {
        e.preventDefault();
        const amount = Number(new FormData(e.target).get('amount'));
        const op = e.submitter ? e.submitter.value : 'withdraw';
        const res = await post(op === 'deposit' ? 'atmDeposit' : 'atmWithdraw', { amount });
        if (done(res, op === 'deposit' ? 'Deposited' : `Took out ${money(amount)}`)) { atm.summary = res; atmRender(); }
    });

    // ══ messages from the client ══════════════════════════════════════════
    window.addEventListener('message', (e) => {
        const d = e.data || {};
        if (d.action === 'open') {
            $('#bank').classList.toggle('is-hidden', d.screen !== 'bank');
            $('#atm').classList.toggle('is-hidden', d.screen !== 'atm');
            if (d.screen === 'bank') {
                bank.overview = d.data;
                bank.view = 'accounts';
                bank.cards = bank.bills = bank.loans = null;
                side();
                render();
            } else {
                atm.cards = (d.data && d.data.cards) || [];
                atm.step = 'cards';
                atm.pin = '';
                atmRender();
            }
        } else if (d.action === 'close') {
            $('#bank').classList.add('is-hidden');
            $('#atm').classList.add('is-hidden');
        }
    });
    window.addEventListener('keydown', (e) => {
        if (e.key !== 'Escape') return;
        if (!$('#bank').classList.contains('is-hidden') || !$('#atm').classList.contains('is-hidden')) post('close');
    });

    if (IN_GAME) {
        fetch(`https://${GetParentResourceName()}/vantaAccent`, { method: 'POST', body: '{}' })
            .then((r) => r.json())
            .then((d) => { if (d && /^#[0-9a-f]{3,8}$/i.test(d.accent || '')) document.documentElement.style.setProperty('--v-accent', d.accent); })
            .catch(() => {});
    }

    // ══ browser preview: sample data (?atm for the ATM) ════════════════════
    if (!IN_GAME) {
        document.body.style.background = 'linear-gradient(180deg, #374151, #111827)';
        const now = Date.now();
        const db = {
            cash: 840,
            accounts: [
                { ref: 'checking', number: 'US04Vanta12345678', type: 'checking', label: 'Checking', balance: 24850, role: 'manage' },
                { ref: 2, number: 'VB48213077', type: 'savings', label: 'Rainy day', balance: 12000, role: 'manage', owned: true },
                { ref: 3, number: 'VB11902345', type: 'job', label: 'ambulance', balance: 182400, role: 'manage' },
            ],
            cards: [{ id: 1, last4: '4821', account: 'Checking', frozen: false }],
            invoices: [
                { id: 7, kind: 'invoice', sender_name: 'EMS', reason: 'Treatment', amount: 750, status: 'unpaid', late: false, at: now - 3600000, due: now + 80000000 },
                { id: 6, kind: 'fine', sender_name: 'Law Enforcement', reason: 'Speeding', amount: 350, status: 'paid', late: false, at: now - 90000000 },
            ],
            statements: [
                { reason: 'Paycheck', amount: 450, at: now - 7200000 },
                { reason: 'Transfer to Alex', amount: -250, at: now - 3600000, actor_name: 'Jordan Vale' },
            ],
        };
        window.BankPreview = (event, data) => {
            const ov = () => ({ name: 'Jordan Vale', cash: db.cash, accounts: db.accounts, score: 642, scoreMin: 300, scoreMax: 850, unpaid: db.invoices.filter((i) => i.status === 'unpaid').length, limits: { cardFee: 50, savingsRate: 0.25 } });
            if (event === 'overview') return ov();
            if (event === 'close') return {};
            if (event === 'atmLogin') return data.pin === '1234' ? { balance: 24850, daily: 200, limit: 5000, fee: 2, quick: [50, 100, 200, 500, 1000], history: db.statements } : { error: 'wrong_pin', message: 'Wrong PIN' };
            if (event === 'atmWithdraw' || event === 'atmDeposit') return { balance: 24850, daily: 200, limit: 5000, fee: 2, quick: [50, 100, 200, 500, 1000], history: db.statements };
            const a = data.action;
            if (a === 'Statements') return { statements: db.statements, members: data.data.account == 3 ? [{ citizenid: 'ABC123', name: 'Sam Cruz', role: 'withdraw', limit: 2000 }] : undefined };
            if (a === 'Cards') return { cards: db.cards };
            if (a === 'Invoices') return { invoices: db.invoices, sent: [{ id: 9, reason: 'Repair kit', amount: 400, at: now - 600000 }] };
            if (a === 'Loans') return { score: 642, min: 300, max: 850, offer: { max: 25000, rate: 18, installments: 10, every: 60 } };
            return { ok: true };
        };
        if (location.search === '?atm') {
            window.postMessage({ action: 'open', screen: 'atm', data: { cards: [{ slot: 4, last4: '4821', holder: 'Jordan Vale', account: 'Checking' }] } }, '*');
        } else {
            window.postMessage({ action: 'open', screen: 'bank', data: window.BankPreview('overview') }, '*');
        }
    }
})();
