-- vanta-banking tables. Created on start by vanta-core's ExecuteSqlFile; existing tables are left alone.
-- A character's checking account is their `bank` money in vanta-core (players.money); everything else is here.

-- Savings, shared, job and gang accounts
CREATE TABLE IF NOT EXISTS `vbank_accounts` (
    `id` INT UNSIGNED NOT NULL AUTO_INCREMENT,
    `number` VARCHAR(20) NOT NULL,
    `type` VARCHAR(10) NOT NULL,          -- savings, shared, job, gang
    `owner` VARCHAR(50) NOT NULL,         -- citizenid (savings, shared) or job/gang name
    `label` VARCHAR(40) NOT NULL,
    `balance` BIGINT NOT NULL DEFAULT 0,
    `frozen` TINYINT(1) NOT NULL DEFAULT 0,
    `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (`id`),
    UNIQUE KEY `number` (`number`),
    KEY `owner` (`owner`, `type`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Who else can use an account, and how much: view < deposit < withdraw < manage
CREATE TABLE IF NOT EXISTS `vbank_members` (
    `account_id` INT UNSIGNED NOT NULL,
    `citizenid` VARCHAR(50) NOT NULL,
    `name` VARCHAR(60) NOT NULL,
    `role` VARCHAR(10) NOT NULL,
    `daily_limit` BIGINT NOT NULL DEFAULT 0, -- most they can take out per day (0 = no limit)
    PRIMARY KEY (`account_id`, `citizenid`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Every movement of money on every account (checking accounts are 'checking:<citizenid>')
CREATE TABLE IF NOT EXISTS `vbank_ledger` (
    `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    `account` VARCHAR(70) NOT NULL,
    `actor` VARCHAR(50) DEFAULT NULL,     -- citizenid of who did it (members on business accounts)
    `actor_name` VARCHAR(60) DEFAULT NULL,
    `amount` BIGINT NOT NULL,             -- signed
    `balance` BIGINT NOT NULL,            -- balance after
    `kind` VARCHAR(16) NOT NULL,          -- deposit, withdraw, transfer, fee, interest, loan, repayment, invoice, fine, paycheck, other
    `reason` VARCHAR(120) NOT NULL,
    `counterparty` VARCHAR(70) DEFAULT NULL,
    `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (`id`),
    KEY `account` (`account`, `id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Debit cards: the card item carries only the card id; the PIN is stored here, hashed
CREATE TABLE IF NOT EXISTS `vbank_cards` (
    `id` INT UNSIGNED NOT NULL AUTO_INCREMENT,
    `number` VARCHAR(19) NOT NULL,
    `citizenid` VARCHAR(50) NOT NULL,     -- card holder (account owner)
    `account` VARCHAR(70) NOT NULL,       -- 'checking' or an account number
    `pin_salt` VARCHAR(16) NOT NULL,
    `pin_hash` VARCHAR(16) NOT NULL,
    `frozen` TINYINT(1) NOT NULL DEFAULT 0,
    `failed` TINYINT UNSIGNED NOT NULL DEFAULT 0,
    `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (`id`),
    UNIQUE KEY `number` (`number`),
    KEY `citizenid` (`citizenid`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Daily totals (ATM withdrawals, member withdrawals) per character per day
CREATE TABLE IF NOT EXISTS `vbank_daily` (
    `day` DATE NOT NULL,
    `citizenid` VARCHAR(50) NOT NULL,
    `kind` VARCHAR(30) NOT NULL,          -- 'atm' or 'member:<account id>'
    `amount` BIGINT NOT NULL DEFAULT 0,
    PRIMARY KEY (`day`, `citizenid`, `kind`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Invoices and fines
CREATE TABLE IF NOT EXISTS `vbank_invoices` (
    `id` INT UNSIGNED NOT NULL AUTO_INCREMENT,
    `kind` VARCHAR(8) NOT NULL,           -- invoice, fine
    `sender_type` VARCHAR(8) NOT NULL,    -- job, player
    `sender` VARCHAR(50) NOT NULL,        -- job name or citizenid
    `sender_name` VARCHAR(60) NOT NULL,
    `recipient` VARCHAR(50) NOT NULL,     -- citizenid
    `amount` BIGINT NOT NULL,
    `reason` VARCHAR(120) NOT NULL,
    `status` VARCHAR(10) NOT NULL DEFAULT 'unpaid', -- unpaid, paid, cancelled
    `late` TINYINT(1) NOT NULL DEFAULT 0,
    `due_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    `paid_at` TIMESTAMP NULL DEFAULT NULL,
    `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (`id`),
    KEY `recipient` (`recipient`, `status`),
    KEY `sender` (`sender`, `status`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Loans
CREATE TABLE IF NOT EXISTS `vbank_loans` (
    `id` INT UNSIGNED NOT NULL AUTO_INCREMENT,
    `citizenid` VARCHAR(50) NOT NULL,
    `principal` BIGINT NOT NULL,
    `owed` BIGINT NOT NULL,               -- still to pay, interest included
    `installment` BIGINT NOT NULL,
    `rate` DECIMAL(5,2) NOT NULL,         -- percent, total over the loan
    `missed` TINYINT UNSIGNED NOT NULL DEFAULT 0,
    `status` VARCHAR(10) NOT NULL DEFAULT 'active', -- active, paid, defaulted
    `next_due` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (`id`),
    KEY `citizenid` (`citizenid`, `status`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Credit score per character (300-850)
CREATE TABLE IF NOT EXISTS `vbank_credit` (
    `citizenid` VARCHAR(50) NOT NULL,
    `score` SMALLINT NOT NULL DEFAULT 600,
    PRIMARY KEY (`citizenid`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
