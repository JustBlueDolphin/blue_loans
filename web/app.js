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
    const purpose = h('select')
    const amount = number({ min: 1, placeholder: '5000' })
    const payments = number({ min: 1, placeholder: '10' })
    const reason = h('textarea', { rows: 3, maxlength: 200, placeholder: 'What is it for?' })
    const hint = h('small')
    const limits = () => {
        const l = lenders.find((x) => x.account === select.value)
        hint.textContent = l ? `Up to ${money(l.maxAmount)} over at most ${plural(l.maxPayments, 'payment')}` + (l.minScore ? ` · needs a score of ${l.minScore}` : '') : ''
        amount.max = l?.maxAmount ?? ''
        payments.max = l?.maxPayments ?? ''
        const keep = purpose.value
        purpose.replaceChildren(...(l?.purposes ?? []).map((p) => h('option', { value: p.id, selected: p.id === keep }, p.label)))
    }
    select.addEventListener('change', limits)
    limits()
    popup('Apply for a loan', [
        h('div', { class: 'form-row' }, h('label', {}, 'Lender', select), hint),
        field('Loan for', purpose, 'Each lender only gives some kinds of loan'),
        field('Amount', amount),
        field('Number of payments', payments, 'The banker sets the interest and how often you pay'),
        field('Reason', reason),
    ], [button('Apply', 'green', () => act('apply', { lender: select.value, purpose: purpose.value, amount: amount.value, payments: payments.value, reason: reason.value }, 'Application sent: a banker will make you an offer'))])
}

function payPopup(loan, all) {
    const amount = number({ min: 1, max: loan.remaining, value: all ? loan.remaining : loan.overdue || loan.installment })
    popup(all ? 'Pay off the loan' : 'Make a payment', [
        field('Amount', amount, `${money(loan.remaining)} left · ${money(data.bank)} in your bank`),
    ], [button(all ? 'Pay off' : 'Pay', 'green', () => act('pay', { id: loan.id, amount: amount.value }, 'Paid'))])
}

function borrowerLoan(loan) {
    const card = h('div', { class: 'card' }, h('h4', {}, h('span', {}, `${loan.purposeLabel} loan · ${loan.lenderLabel} · #${loan.id}`), tag(loan)))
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
        line('Loan for', loan.purposeLabel),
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
        line('Loan for', loan.purposeLabel),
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
            line('Gives', l.purposes.map((p) => p.label).join(', ')),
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

// Admin (/loansadmin) ---------------------------------------------------------------------------------------------

let adminPick = null // lender account shown, or 'new'
let removing = false // second tap on Remove

function toggle(label, checked) {
    const input = h('input', { type: 'checkbox', class: 'toggle', checked })
    return { input, row: h('label', { class: 'toggle-row' }, input, h('span', {}, label)) }
}

function lenderForm(lender) {
    const isNew = !lender
    const free = data.jobs.filter((j) => !data.lenders.some((l) => l.account === j.name))
    if (isNew && free.length === 0) {
        return h('div', { class: 'card' }, h('h4', {}, 'New lender'),
            h('p', { class: 'note' }, 'Every job is already a lender. Make a new job first.'))
    }
    // Jobs with money first: those are the ones that can lend straight away.
    const jobOption = (j) => h('option', { value: j.name }, `${j.label} · ${j.name} · ${j.balance == null ? 'no account yet' : money(j.balance)}`)
    const funded = free.filter((j) => j.balance != null).sort((a, b) => b.balance - a.balance)
    const unfunded = free.filter((j) => j.balance == null)
    const account = isNew ? h('select', {},
        funded.length > 0 && h('optgroup', { label: 'Has a bank account' }, funded.map(jobOption)),
        unfunded.length > 0 && h('optgroup', { label: 'Account made when added' }, unfunded.map(jobOption))) : null
    const jobOf = () => data.jobs.find((j) => j.name === (isNew ? account.value : lender.account))
    const label = h('input', { type: 'text', maxlength: 64, value: lender?.label ?? jobOf()?.label ?? '' })
    const maxAmount = number({ min: 1, value: lender?.maxAmount ?? 50000 })
    const maxRate = number({ min: 0, max: 1000, value: lender?.maxRate ?? 25 })
    const maxPayments = number({ min: 1, max: 1000, value: lender?.maxPayments ?? 30 })
    const minScore = number({ min: 0, max: data.scoreMax, value: lender?.minScore ?? 0 })
    // The job's own grades by name. A job the framework does not know (an account only) falls back to a number.
    const gradeChoices = (job, pick) => [
        h('option', { value: '' }, 'Boss grades only'),
        ...(job?.grades ?? []).map((g) => h('option', { value: g.level, selected: g.level === pick }, `${g.name} (grade ${g.level}) and up${g.boss ? ' · boss' : ''}`)),
    ]
    const minGrade = jobOf()
        ? h('select', {}, gradeChoices(jobOf(), lender?.minGrade))
        : number({ min: 0, max: 100, placeholder: 'Boss grades only', value: lender && lender.minGrade >= 0 ? lender.minGrade : null })
    const purposes = data.purposes.map((p) => ({ ...p, ...toggle(p.label, lender ? lender.purposes.includes(p.id) : true) }))
    const picked = () => purposes.filter((p) => p.input.checked)
    const enabled = toggle('Taking applications', lender ? lender.enabled : true)
    const summary = h('p', { class: 'preview' })
    const error = h('p', { class: 'error' })
    const save = button(isNew ? 'Add lender' : 'Save', 'green', submit)

    if (account) account.addEventListener('change', () => {
        const job = jobOf()
        label.value = job?.label ?? label.value
        if (minGrade.tagName === 'SELECT') minGrade.replaceChildren(...gradeChoices(job))
        update()
    })

    const whole = (input) => (input.value === '' ? null : Number(input.value))
    function problem() {
        const amount = whole(maxAmount), rate = whole(maxRate), payments = whole(maxPayments), score = whole(minScore), grade = whole(minGrade)
        if (!label.value.trim()) return 'Give it a name players see'
        if (picked().length === 0) return 'Pick at least one kind of loan it gives'
        if (!Number.isInteger(amount) || amount < 1) return 'Largest loan must be at least 1'
        if (!Number.isInteger(rate) || rate < 0 || rate > 1000) return 'Highest interest must be 0 to 1000%'
        if (!Number.isInteger(payments) || payments < 1 || payments > 1000) return 'Most payments must be 1 to 1000'
        if (score != null && (!Number.isInteger(score) || score < 0 || score > data.scoreMax)) return `Lowest credit score must be 0 to ${data.scoreMax}`
        if (grade != null && (!Number.isInteger(grade) || grade < 0 || grade > 100)) return 'Lowest grade must be 0 to 100, or empty'
        return null
    }
    function update() {
        const why = problem()
        error.textContent = why ?? ''
        save.disabled = !!why || busy
        const score = whole(minScore)
        const grade = whole(minGrade)
        const gradeName = jobOf()?.grades.find((g) => g.level === grade)?.name
        summary.textContent = why ? '' :
            `${enabled.input.checked ? 'Players can borrow' : 'Closed to new applications. When open, players can borrow'} ` +
            `for ${picked().map((p) => p.label.toLowerCase()).join(', ')} up to ${money(whole(maxAmount))} ` +
            `over at most ${plural(whole(maxPayments), 'payment')}, at up to ${whole(maxRate)}% interest` +
            (score ? `, with a credit score of ${score} or more` : '') + '. ' +
            `The desk is run by ${grade == null ? 'boss grades' : `${gradeName ?? `grade ${grade}`} and up`}.`
    }
    async function submit() {
        const accountId = isNew ? account.value : lender.account
        const done = await act('adminSave', {
            account: accountId, label: label.value.trim(), max_amount: whole(maxAmount), max_rate: whole(maxRate),
            max_payments: whole(maxPayments), min_score: whole(minScore) ?? 0, min_grade: whole(minGrade), purposes: picked().map((p) => p.id), enabled: enabled.input.checked,
        }, isNew ? 'Lender added' : 'Lender saved')
        if (done) {
            adminPick = accountId
            render()
        }
    }
    for (const input of [label, maxAmount, maxRate, maxPayments, minScore, minGrade]) input.addEventListener('input', update)
    minGrade.addEventListener('change', update)
    for (const input of [enabled.input, ...purposes.map((p) => p.input)]) input.addEventListener('change', update)
    update()

    const open = lender ? lender.active + lender.defaulted : 0
    const remove = !isNew && button(removing ? 'Tap again to remove' : 'Remove lender', 'orange', async () => {
        if (!removing) {
            removing = true
            return render()
        }
        removing = false
        if (await act('adminRemove', lender.account, 'Lender removed')) {
            adminPick = null
            render()
        }
    }, open > 0)

    return h('div', { class: 'card form' },
        h('h4', {}, h('span', {}, isNew ? 'New lender' : lender.label),
            lender && h('span', { class: `tag ${lender.enabled ? 'green' : 'grey'}` }, lender.enabled ? 'Open' : 'Closed')),
        isNew ? field('Job', account, 'Loans are paid out of its Renewed-Banking account, and payments go back into it') : line('Job account', lender.account),
        field('Name players see', label),
        h('div', { class: 'grid-2' },
            field('Largest loan', maxAmount),
            field('Highest interest %', maxRate, 'Flat, on the whole loan'),
            field('Most payments', maxPayments),
            field('Lowest credit score', minScore, '0 lends to anyone'),
            field('Who runs the loan desk', minGrade, 'Boss grades always can'),
        ),
        h('div', { class: 'purpose-group' }, h('span', { class: 'group-label' }, 'Kinds of loan it gives'),
            h('div', { class: 'purposes' }, purposes.map((p) => p.row))),
        enabled.row,
        summary,
        error,
        h('div', { class: 'btns-row' }, save, remove),
        open > 0 && h('p', { class: 'note' }, `It has ${plural(open, 'open loan')}: close it to new applications instead of removing it.`),
    )
}

function renderAdmin() {
    $('title').textContent = 'Lenders'
    if (adminPick !== 'new' && !data.lenders.some((l) => l.account === adminPick)) adminPick = data.lenders[0]?.account ?? 'new'
    const add = button('Add a lender', 'green', () => ((adminPick = 'new'), (removing = false), render()))
    add.classList.add('wide')
    $('aside').replaceChildren(
        add,
        h('div', { class: 'spacer' }),
        ...data.lenders.map((l) =>
            h('div', { class: 'card clickable' + (l.account === adminPick ? ' selected' : ''), onclick: () => ((adminPick = l.account), (removing = false), render()) },
                h('h4', {}, h('span', {}, l.label), h('span', { class: `tag ${l.enabled ? 'green' : 'grey'}` }, l.enabled ? 'Open' : 'Closed')),
                line('Balance', l.balance == null ? 'No account' : money(l.balance), l.balance == null ? 'red-text' : 'green-text'),
                line('Gives', l.purposes.map((id) => data.purposes.find((p) => p.id === id)?.label ?? id).join(', ')),
                line('Lent out', money(l.out)),
                line('Open loans', l.defaulted ? `${l.active + l.defaulted} · ${l.defaulted} defaulted` : l.active, l.defaulted ? 'red-text' : null),
                l.waiting > 0 && line('Applications and offers', l.waiting),
            )),
    )
    $('content').replaceChildren(lenderForm(data.lenders.find((l) => l.account === adminPick)))
}

// Open / close ---------------------------------------------------------------------------------------------------

function render() {
    if (view === 'desk') renderDesk()
    else if (view === 'admin') renderAdmin()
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
    view = data = adminPick = null
    removing = false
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

// Browser preview (not in game): ?desk for the loan desk, ?admin for /loansadmin. Actions only show their toast.
function mock(name, body) {
    if (name === 'call') return ['borrower', 'desk', 'admin'].includes(body.name) ? null : { ok: true, message: 'Done (preview)' }
    return true
}

if (!inGame) {
    const now = Math.floor(Date.now() / 1000)
    const credit = { score: 645, band: 'Fair', onTime: 12, paidOff: 1, missed: 2, defaults: 0, debt: 8400, open: 1 }
    const purposes = [{ id: 'personal', label: 'Personal' }, { id: 'car', label: 'Car' }, { id: 'house', label: 'House' }, { id: 'business', label: 'Business' }]
    const loan = (o) => ({ lenderLabel: 'Maze Bank', lender: 'bank', borrower: 'Maria Lopez', purpose: 'business', purposeLabel: 'Business', requested: 10000, requestedPayments: 10,
        reason: 'Down payment on a food truck', principal: 10000, rate: 12, total: 11200, paid: 2800, remaining: 8400, payments: 10,
        installment: 1120, interval: 24, nextDue: now + 7200, overdue: 0, missed: 0, banker: 'Sam Carter', expiresAt: now + 86400, ...o })
    const desk = location.search.includes('desk')
    if (location.search.includes('admin')) window.postMessage({ action: 'open', view: 'admin', data: {
        currency: '$', scoreMax: 850, purposes,
        lenders: [
            { account: 'bank', label: 'Maze Bank', maxAmount: 50000, maxRate: 25, maxPayments: 30, minScore: 0, minGrade: -1, enabled: true, purposes: ['personal', 'car', 'house', 'business'], balance: 482000, active: 7, defaulted: 1, waiting: 2, out: 61400 },
            { account: 'state', label: 'State of San Andreas', maxAmount: 100000, maxRate: 8, maxPayments: 60, minScore: 600, minGrade: 2, enabled: false, purposes: ['house', 'business'], balance: 1200000, active: 0, defaulted: 0, waiting: 0, out: 0 },
        ],
        jobs: [
            { name: 'bank', label: 'Maze Bank', balance: 482000, grades: [{ level: 0, name: 'Teller' }, { level: 1, name: 'Banker' }, { level: 2, name: 'Loan Officer' }, { level: 3, name: 'Manager', boss: true }] },
            { name: 'state', label: 'State of San Andreas', balance: 1200000, grades: [{ level: 0, name: 'Clerk' }, { level: 1, name: 'Treasurer' }, { level: 2, name: 'Governor', boss: true }] },
            { name: 'mechanic', label: 'Los Santos Customs', balance: 215400, grades: [{ level: 0, name: 'Recruit' }, { level: 4, name: 'Boss', boss: true }] },
            { name: 'realestate', label: 'Dynasty 8', balance: null, grades: [{ level: 0, name: 'Agent' }, { level: 3, name: 'Broker', boss: true }] },
        ],
    } }, '*')
    else window.postMessage({ action: 'open', view: desk ? 'desk' : 'borrower', data: desk ? {
        currency: '$', interval: { min: 1, max: 168, default: 24 },
        lenders: [{ account: 'bank', label: 'Maze Bank', balance: 482000, maxAmount: 50000, maxRate: 25, maxPayments: 30, minScore: 0, purposes },
            { account: 'state', label: 'State of San Andreas', balance: 1200000, maxAmount: 100000, maxRate: 8, maxPayments: 60, minScore: 600, purposes: purposes.slice(2) }],
        applications: [loan({ id: 14, status: 'applied', credit }), loan({ id: 15, status: 'offered', borrower: 'Sam Carter', credit: { ...credit, score: 702, band: 'Good' } })],
        loans: [loan({ id: 9, status: 'defaulted', overdue: 6300, remaining: 6300, missed: 3 }), loan({ id: 11, status: 'active', overdue: 1120, missed: 1 }), loan({ id: 12, status: 'active' })],
    } : {
        currency: '$', bank: 23450, credit,
        lenders: [{ account: 'bank', label: 'Maze Bank', maxAmount: 50000, maxPayments: 30, maxRate: 25, minScore: 0, purposes },
            { account: 'pdm', label: 'Premium Deluxe Motorsport', maxAmount: 80000, maxPayments: 20, maxRate: 15, minScore: 0, purposes: [purposes[1]] }],
        loans: [loan({ id: 15, status: 'offered' }), loan({ id: 12, status: 'active', overdue: 1120, missed: 1 }), loan({ id: 16, status: 'applied', lenderLabel: 'State of San Andreas' }),
            loan({ id: 3, status: 'paid', paid: 5600 })],
    } }, '*')
    document.body.style.background = '#111'
}
