// The loans screen: the borrower view and the banker's loan desk. Text from players is only ever set with
// textContent (through h()), never as HTML.
const inGame = typeof GetParentResourceName === 'function'
const RESOURCE = inGame ? GetParentResourceName() : 'blue_loans'

const $ = (id) => document.getElementById(id)
let view = null // 'borrower' | 'desk'
let data = null
let deskLender = null
let deskTab = 'applications'
let busy = false

function h(tag, attrs = {}, ...children) {
    const el = document.createElement(tag)
    for (const [key, value] of Object.entries(attrs)) {
        if (value == null || value === false) continue
        if (key.startsWith('on')) el.addEventListener(key.slice(2), value)
        else if (key === 'class') el.className = value
        else el.setAttribute(key, value === true ? '' : value)
    }
    for (const child of children.flat()) {
        if (child == null || child === false) continue
        el.append(child instanceof Node ? child : document.createTextNode(String(child)))
    }
    return el
}

const money = (n) => (data?.currency ?? '$') + Math.round(Number(n) || 0).toLocaleString('en-US')
const when = (seconds) =>
    new Date(seconds * 1000).toLocaleString('en-GB', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' })
const plural = (n, word) => `${n} ${word}${n === 1 ? '' : 's'}`

async function post(name, body = {}) {
    if (!inGame) return mock(name, body)
    try {
        const response = await fetch(`https://${RESOURCE}/${name}`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json; charset=UTF-8' },
            body: JSON.stringify(body),
        })
        return await response.json()
    } catch {
        return null
    }
}

const call = (name, body) => post('call', { name, data: body })

let noticeTimer
function notify(text, error = false) {
    const el = $('notification')
    el.textContent = text
    el.className = 'notification' + (error ? ' error' : '')
    el.hidden = false
    clearTimeout(noticeTimer)
    noticeTimer = setTimeout(() => (el.hidden = true), 4000)
}

// Status ---------------------------------------------------------------------------------------------------------

const STATUS = {
    applied: ['Waiting for a banker', 'grey'],
    offered: ['Offer', 'orange'],
    active: ['Active', 'green'],
    defaulted: ['Defaulted', 'red'],
    paid: ['Paid off', 'green'],
    declined: ['Declined', 'grey'],
    cancelled: ['Cancelled', 'grey'],
    expired: ['Expired', 'grey'],
}

function tag(loan) {
    if (loan.status === 'active' && loan.overdue > 0) return h('span', { class: 'tag orange' }, 'Overdue')
    const [label, colour] = STATUS[loan.status] ?? [loan.status, 'grey']
    return h('span', { class: `tag ${colour}` }, label)
}

const line = (label, value, cls) => h('div', { class: 'line' }, h('span', {}, label), h('span', { class: cls }, value))
const bar = (part, whole, orange) =>
    h('div', { class: 'bar' + (orange ? ' orange' : '') }, h('div', { style: `width:${Math.min(100, (part / Math.max(1, whole)) * 100)}%` }))
const button = (label, colour, onclick, disabled) => h('button', { class: `btn btn-${colour}`, onclick, disabled: disabled || busy }, label)

function terms(loan) {
    return `${plural(loan.payments, 'payment')} of ${money(loan.installment)} every ${plural(loan.interval, 'hour')}`
}

// Popups ---------------------------------------------------------------------------------------------------------

function field(label, input, hint) {
    return h('div', { class: 'form-row' }, h('label', {}, label, input), hint && h('small', {}, hint))
}

function popup(title, body, buttons) {
    $('popup-title').textContent = title
    $('popup-body').replaceChildren(...body)
    $('popup-error').textContent = ''
    $('popup-buttons').replaceChildren(...buttons, button('Back', 'grey', closePopup))
    $('popup').hidden = false
    $('popup-body').querySelector('input, select, textarea')?.focus()
}

function closePopup() {
    $('popup').hidden = true
}

async function act(name, body, done) {
    if (busy) return
    busy = true
    const result = await call(name, body)
    busy = false
    if (!result?.ok) {
        const message = result?.error ?? 'That did not work'
        if (!$('popup').hidden) $('popup-error').textContent = message
        else notify(message, true)
        return false
    }
    closePopup()
    notify(result.message ?? done)
    await refresh()
    return true
}

const number = (attrs) => h('input', { type: 'number', step: 1, ...attrs })

// Borrower -------------------------------------------------------------------------------------------------------

function applyPopup() {
    const lenders = data.lenders
    const select = h('select', {}, lenders.map((l) => h('option', { value: l.account }, `${l.label} · up to ${money(l.maxAmount)}`)))
    const amount = number({ min: 1, placeholder: '5000' })
    const payments = number({ min: 1, placeholder: '10' })
    const reason = h('textarea', { rows: 3, maxlength: 200, placeholder: 'What is it for?' })
    const hint = h('small')
    const limits = () => {
        const l = lenders.find((x) => x.account === select.value)
        hint.textContent = l ? `Up to ${money(l.maxAmount)} over at most ${plural(l.maxPayments, 'payment')}` + (l.minScore ? ` · needs a score of ${l.minScore}` : '') : ''
        amount.max = l?.maxAmount ?? ''
        payments.max = l?.maxPayments ?? ''
    }
    select.addEventListener('change', limits)
    limits()
    popup('Apply for a loan', [
        h('div', { class: 'form-row' }, h('label', {}, 'Lender', select), hint),
        field('Amount', amount),
        field('Number of payments', payments, 'The banker sets the interest and how often you pay'),
        field('Reason', reason),
    ], [button('Apply', 'green', () => act('apply', { lender: select.value, amount: amount.value, payments: payments.value, reason: reason.value }, 'Application sent: a banker will make you an offer'))])
}

function payPopup(loan, all) {
    const amount = number({ min: 1, max: loan.remaining, value: all ? loan.remaining : loan.overdue || loan.installment })
    popup(all ? 'Pay off the loan' : 'Make a payment', [
        field('Amount', amount, `${money(loan.remaining)} left · ${money(data.bank)} in your bank`),
    ], [button(all ? 'Pay off' : 'Pay', 'green', () => act('pay', { id: loan.id, amount: amount.value }, 'Paid'))])
}

function borrowerLoan(loan) {
    const card = h('div', { class: 'card' }, h('h4', {}, h('span', {}, `${loan.lenderLabel} · #${loan.id}`), tag(loan)))
    if (loan.status === 'applied') {
        card.append(
            line('Asked for', money(loan.requested)),
            line('Payments', loan.requestedPayments),
            loan.reason && h('p', { class: 'note' }, loan.reason),
            h('div', { class: 'btns-row' }, button('Cancel application', 'grey', () => act('cancel', { id: loan.id }, 'Application cancelled'))),
        )
    } else if (loan.status === 'offered') {
        card.append(
            line('You get', money(loan.principal), 'green-text'),
            line('Interest', `${loan.rate}%`),
            line('You pay back', money(loan.total)),
            line('Payments', terms(loan)),
            line('Offer ends', when(loan.expiresAt)),
            loan.banker && line('Banker', loan.banker),
            h('p', { class: 'note' }, 'Payments come out of your bank automatically. A missed payment adds a late fee and lowers your credit score.'),
            h('div', { class: 'btns-row' },
                button('Accept offer', 'green', () => act('accept', { id: loan.id }, 'Loan paid into your bank')),
                button('Decline', 'orange', () => act('cancel', { id: loan.id }, 'Offer declined'))),
        )
    } else if (loan.status === 'active' || loan.status === 'defaulted') {
        card.append(
            line('Left to pay', `${money(loan.remaining)} of ${money(loan.total)}`),
            bar(loan.paid, loan.total, loan.overdue > 0),
            loan.overdue > 0 && line('Overdue now', money(loan.overdue), loan.status === 'defaulted' ? 'red-text' : 'orange-text'),
            loan.status === 'active' && line('Next payment', `${money(Math.min(loan.installment, loan.remaining))} · ${when(loan.nextDue)}`),
            loan.missed > 0 && line('Missed payments', loan.missed, 'orange-text'),
            loan.status === 'defaulted' && h('p', { class: 'note' }, 'This loan has defaulted: the whole balance is due, and money reaching your bank goes to it first.'),
            h('div', { class: 'btns-row' },
                button('Pay', 'green', () => payPopup(loan, false)),
                button('Pay off', 'grey', () => payPopup(loan, true))),
        )
    } else {
        card.append(line(loan.status === 'paid' ? 'Paid' : 'Asked for', money(loan.status === 'paid' ? loan.paid : loan.requested)))
    }
    return card
}

function renderBorrower() {
    $('title').textContent = 'Loans'
    const c = data.credit
    const applyButton = button('Apply for a loan', 'green', applyPopup, data.lenders.length === 0)
    applyButton.classList.add('wide')
    const scoreColour = c.score < 580 ? 'red-text' : c.score < 670 ? 'orange-text' : 'green-text'
    $('aside').replaceChildren(
        h('div', { class: 'card' },
            h('h4', {}, 'Credit score'),
            h('div', { class: `score ${scoreColour}` }, c.score),
            h('div', { class: 'band' }, c.band),
            bar(c.score - 300, 550),
            line('Payments on time', c.onTime),
            line('Loans paid off', c.paidOff),
            line('Missed payments', c.missed, c.missed ? 'orange-text' : null),
            line('Defaults', c.defaults, c.defaults ? 'red-text' : null),
        ),
        h('div', { class: 'card' },
            line('Owed on loans', money(c.debt)),
            line('In your bank', money(data.bank)),
            applyButton,
        ),
    )
    const open = data.loans.filter((l) => ['applied', 'offered', 'active', 'defaulted'].includes(l.status))
    const closed = data.loans.filter((l) => !open.includes(l))
    $('content').replaceChildren(
        h('h3', { class: 'heading' }, 'Your loans'),
        ...(open.length ? open.map(borrowerLoan) : [h('p', { class: 'empty' }, data.lenders.length ? 'You have no loans' : 'No lender is taking applications right now')]),
        closed.length > 0 && h('h3', { class: 'heading' }, 'Past loans'),
        ...closed.map(borrowerLoan),
    )
}

// Loan desk ------------------------------------------------------------------------------------------------------

function offerPopup(loan, lender) {
    const amount = number({ min: 1, max: lender.maxAmount, value: Math.min(loan.requested, lender.maxAmount) })
    const rate = number({ min: 0, max: lender.maxRate, value: Math.min(10, lender.maxRate) })
    const payments = number({ min: 1, max: lender.maxPayments, value: Math.min(loan.requestedPayments, lender.maxPayments) })
    const interval = number({ min: data.interval.min, max: data.interval.max, value: data.interval.default })
    const preview = h('p', { class: 'preview' })
    const update = () => {
        const a = Math.floor(Number(amount.value)) || 0
        const total = a + Math.ceil((a * (Math.floor(Number(rate.value)) || 0)) / 100)
        const n = Math.max(1, Math.floor(Number(payments.value)) || 1)
        preview.textContent = `They pay back ${money(total)}: ${plural(n, 'payment')} of ${money(Math.ceil(total / n))}`
    }
    for (const input of [amount, rate, payments]) input.addEventListener('input', update)
    update()
    popup(`Offer to ${loan.borrower}`, [
        field('Amount', amount, `Up to ${money(lender.maxAmount)} · ${lender.label} holds ${money(lender.balance)}`),
        field('Interest %', rate, `Flat, up to ${lender.maxRate}%`),
        field('Number of payments', payments, `Up to ${lender.maxPayments}`),
        field('Hours between payments', interval, `${data.interval.min} to ${data.interval.max}, real time`),
        preview,
    ], [button('Send offer', 'green', () => act('offer', { id: loan.id, amount: amount.value, rate: rate.value, payments: payments.value, interval: interval.value }, 'Offer sent'))])
}

function application(loan, lender) {
    const c = loan.credit
    const card = h('div', { class: 'card' }, h('h4', {}, h('span', {}, `${loan.borrower} · #${loan.id}`), tag(loan)))
    card.append(
        line('Credit score', `${c.score} · ${c.band}`, c.score < 580 ? 'red-text' : c.score < 670 ? 'orange-text' : 'green-text'),
        line('History', `${c.onTime} on time · ${c.paidOff} paid off · ${c.missed} missed · ${c.defaults} defaults`),
        line('Owes on other loans', `${money(c.debt)} · ${plural(c.open, 'open loan')}`),
        line('Asks for', `${money(loan.requested)} over ${plural(loan.requestedPayments, 'payment')}`),
        loan.reason && h('p', { class: 'note' }, loan.reason),
    )
    if (loan.status === 'offered') {
        card.append(
            line('Offered', `${money(loan.principal)} at ${loan.rate}% · ${terms(loan)}`, 'orange-text'),
            line('Offer ends', when(loan.expiresAt)),
            h('div', { class: 'btns-row' }, button('Withdraw offer', 'orange', () => act('refuse', { id: loan.id }, 'Offer withdrawn'))),
        )
    } else if (loan.self) {
        card.append(h('p', { class: 'note' }, 'Your own application: another banker has to handle it.'))
    } else {
        card.append(h('div', { class: 'btns-row' },
            button('Make offer', 'green', () => offerPopup(loan, lender)),
            button('Decline', 'orange', () => act('refuse', { id: loan.id }, 'Application declined'))))
    }
    return card
}

function deskLoanCard(loan) {
    return h('div', { class: 'card' },
        h('h4', {}, h('span', {}, `${loan.borrower} · #${loan.id}`), tag(loan)),
        line('Left to pay', `${money(loan.remaining)} of ${money(loan.total)}`),
        bar(loan.paid, loan.total, loan.overdue > 0),
        loan.overdue > 0 && line('Overdue', money(loan.overdue), loan.status === 'defaulted' ? 'red-text' : 'orange-text'),
        loan.status === 'active' && line('Next payment', `${money(Math.min(loan.installment, loan.remaining))} · ${when(loan.nextDue)}`),
        line('Missed payments', loan.missed, loan.missed ? 'orange-text' : null),
        line('Terms', `${money(loan.principal)} at ${loan.rate}% · ${terms(loan)}`),
        loan.banker && line('Banker', loan.banker),
    )
}

function renderDesk() {
    $('title').textContent = 'Loan desk'
    if (!data.lenders.some((l) => l.account === deskLender)) deskLender = data.lenders[0]?.account
    const lender = data.lenders.find((l) => l.account === deskLender)
    $('aside').replaceChildren(...data.lenders.map((l) =>
        h('div', { class: 'card clickable' + (l.account === deskLender ? ' selected' : ''), onclick: () => ((deskLender = l.account), renderDesk()) },
            h('h4', {}, l.label),
            line('Balance', money(l.balance), 'green-text'),
            line('Largest loan', money(l.maxAmount)),
            line('Interest up to', `${l.maxRate}%`),
            l.minScore > 0 && line('Lowest score', l.minScore),
        )))
    const apps = data.applications.filter((l) => l.lender === deskLender)
    const active = data.loans.filter((l) => l.lender === deskLender)
    const tabs = h('div', { class: 'tabs' },
        button(`Applications (${apps.length})`, deskTab === 'applications' ? 'green' : 'grey', () => ((deskTab = 'applications'), renderDesk())),
        button(`Loans (${active.length})`, deskTab === 'loans' ? 'green' : 'grey', () => ((deskTab = 'loans'), renderDesk())))
    const list = deskTab === 'applications' ? apps.map((l) => application(l, lender)) : active.map(deskLoanCard)
    $('content').replaceChildren(
        h('h3', { class: 'heading' }, h('span', {}, lender?.label ?? ''), tabs),
        ...(list.length ? list : [h('p', { class: 'empty' }, deskTab === 'applications' ? 'No applications waiting' : 'No open loans')]),
    )
}

// Open / close ---------------------------------------------------------------------------------------------------

function render() {
    if (view === 'desk') renderDesk()
    else renderBorrower()
}

async function refresh() {
    const next = await call(view)
    if (next) {
        data = next
        render()
    }
}

function close() {
    $('main').hidden = true
    closePopup()
    view = data = null
    post('close')
}

window.addEventListener('message', (event) => {
    const message = event.data
    if (message?.action !== 'open') return
    view = message.view
    data = message.data
    $('main').hidden = false
    render()
})

window.addEventListener('keydown', (event) => {
    if (event.key !== 'Escape' || $('main').hidden) return
    if (!$('popup').hidden) closePopup()
    else close()
})

$('close').addEventListener('click', close)

// Browser preview (not in game): open ?desk for the loan desk. Actions only show their toast.
function mock(name, body) {
    if (name === 'call') return ['borrower', 'desk'].includes(body.name) ? null : { ok: true, message: 'Done (preview)' }
    return true
}

if (!inGame) {
    const now = Math.floor(Date.now() / 1000)
    const credit = { score: 645, band: 'Fair', onTime: 12, paidOff: 1, missed: 2, defaults: 0, debt: 8400, open: 1 }
    const loan = (o) => ({ lenderLabel: 'Maze Bank', lender: 'bank', borrower: 'Maria Lopez', requested: 10000, requestedPayments: 10,
        reason: 'Down payment on a food truck', principal: 10000, rate: 12, total: 11200, paid: 2800, remaining: 8400, payments: 10,
        installment: 1120, interval: 24, nextDue: now + 7200, overdue: 0, missed: 0, banker: 'Sam Carter', expiresAt: now + 86400, ...o })
    const desk = location.search.includes('desk')
    window.postMessage({ action: 'open', view: desk ? 'desk' : 'borrower', data: desk ? {
        currency: '$', interval: { min: 1, max: 168, default: 24 },
        lenders: [{ account: 'bank', label: 'Maze Bank', balance: 482000, maxAmount: 50000, maxRate: 25, maxPayments: 30, minScore: 0 },
            { account: 'state', label: 'State of San Andreas', balance: 1200000, maxAmount: 100000, maxRate: 8, maxPayments: 60, minScore: 600 }],
        applications: [loan({ id: 14, status: 'applied', credit }), loan({ id: 15, status: 'offered', borrower: 'Sam Carter', credit: { ...credit, score: 702, band: 'Good' } })],
        loans: [loan({ id: 9, status: 'defaulted', overdue: 6300, remaining: 6300, missed: 3 }), loan({ id: 11, status: 'active', overdue: 1120, missed: 1 }), loan({ id: 12, status: 'active' })],
    } : {
        currency: '$', bank: 23450, credit,
        lenders: [{ account: 'bank', label: 'Maze Bank', maxAmount: 50000, maxPayments: 30, maxRate: 25, minScore: 0 }],
        loans: [loan({ id: 15, status: 'offered' }), loan({ id: 12, status: 'active', overdue: 1120, missed: 1 }), loan({ id: 16, status: 'applied', lenderLabel: 'State of San Andreas' }),
            loan({ id: 3, status: 'paid', paid: 5600 })],
    } }, '*')
    document.body.style.background = '#111'
}
