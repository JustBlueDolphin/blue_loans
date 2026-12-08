-- Tuning. Lenders (which business accounts lend, and their limits) are set in game with /loansadmin.
Config = {
    -- Players open Loans (and bankers the Loan desk) at these peds: Renewed-Banking's bank tellers.
    tellerModels = { 'u_m_m_bankman', 'ig_barry' },
    targetDistance = 3.0,

    currency = '$',

    score = {
        start = 600, -- no history yet
        min = 300,
        max = 850,
        onTime = 5,     -- each payment made in time
        paidOff = 20,   -- each loan paid off without a default
        missed = -30,   -- each missed payment
        default = -120, -- each default
    },
    -- Upper bounds (not included), lowest first.
    bands = { { 580, 'Poor' }, { 670, 'Fair' }, { 740, 'Good' }, { 800, 'Very good' }, { 851, 'Excellent' } },

    graceHours = 24,      -- time online with a payment overdue before it counts as missed
    lateFeePercent = 5,   -- of one payment, added to the loan for each miss
    defaultAfter = 3,     -- missed payments before the loan defaults and the whole balance is due

    offerHours = 48,          -- an offer the borrower has not accepted expires
    applicationHours = 168,   -- an application nobody answered expires
    maxOpenLoans = 2,         -- active or defaulted loans one person may have
    blockIfDefaulted = true,  -- nobody with a defaulted loan may apply anywhere

    -- What a loan can be for. Each lender picks which of these it gives in /loansadmin (a car dealer: Car only).
    purposes = {
        { id = 'personal', label = 'Personal' },
        { id = 'car', label = 'Car' },
        { id = 'house', label = 'House' },
        { id = 'business', label = 'Business' },
    },

    interval = { min = 1, max = 168, default = 24 }, -- hours between payments, real time
    maxReasonLength = 200,

    tickSeconds = 60, -- how often payments are collected and misses counted
    versionCheck = true, -- check GitHub Releases on server startup via ox_lib
}
