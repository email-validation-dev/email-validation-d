/// The words of the API. In results every word is a string, so one that the API adds later reaches you as it is.
module email_validation.vocabulary;

import std.algorithm.searching : canFind;

/// The version of this SDK, sent in the User-Agent header.
enum sdkVersion = "1.0.3";
///
enum defaultBaseUrl = "https://api.email-validation.org";
/// EU data residency: the same API, validated and stored in the EU.
enum euBaseUrl = "https://api-eu.email-validation.org";
///
enum sandboxDomain = "sandbox.email-validation.org";
/// Seconds a delivery's timestamp may be from now.
enum defaultWebhookTolerance = 300;

/// What a check says of an address.
immutable string[] statuses = [
    "valid", "invalid", "catch_all", "unknown", "disposable",
];

/// Why; the reasons of unknown come last.
immutable string[] reasons = [
    "accepted", "alias", "normalized", "low_engagement", "high_engagement", "trusted_catch_all", "ai_agent",
    "role_account", "abuse_linked", "suppressed", "trap_pattern", "spamtrap", "complainer", "no_mailbox",
    "no_inbound_mail", "invalid_syntax", "likely_typo", "no_dns", "mailbox_full", "unroutable", "unspecified",
    "catch_all", "role_catch_all", "forwarding_domain", "disposable", "server_unavailable", "temporary_error",
    "greylisted", "anti_spam_block", "timeout", "internal_error",
];

/// What to do with an address.
immutable string[] actions = [
    "send", "send_with_caution", "remove", "retry_later",
];

/// Who runs the mailbox.
immutable string[] smtpProviders = [
    "google", "microsoft", "yahoo", "apple", "zoho", "proton", "fastmail", "gmx", "yandex", "mailru", "amazon",
    "mimecast", "proofpoint", "barracuda", "other",
];

///
immutable string[] bulkJobStatuses = [
    "analyzing", "ready", "queued", "running", "cancelling", "finalizing", "completed", "failed", "cancelled",
    "expired",
];

/// A job in one of these never changes again.
immutable string[] terminalBulkJobStatuses = [
    "completed", "failed", "cancelled", "expired",
];

/// Why a job failed, or waits in ready.
immutable string[] bulkJobErrorCodes = [
    "invalid_csv", "too_many_rows", "empty_file", "email_column_not_found", "upload_missing",
    "pipeline_mismatch", "missing_results", "internal_error", "insufficient_credits", "upstream_capacity",
    "account_suspended", "billing_hold", "invalid_key", "forbidden_scope", "key_daily_cap", "upload_expired",
];

/// The API's own error codes.
immutable string[] errorCodes = [
    "invalid_request", "unauthorized", "insufficient_credits", "forbidden", "forbidden_origin", "not_found",
    "conflict", "length_required", "payload_too_large", "rate_limited", "abuse_throttled", "key_daily_cap",
    "internal_error", "service_unavailable", "upstream_capacity",
];

/// The SDK's own codes.
immutable string[] clientErrorCodes = [
    "connection_error", "timeout", "unexpected_response",
];

///
immutable string[] webhookEvents = [
    "bulk.completed", "bulk.failed", "credits.low", "credits.expiring", "webhook.test",
];

/// The status that a reason belongs to; null for a reason this version does not know.
string reasonStatus(const(char)[] reason)
{
    return groupOf(reasonsByStatus, reason);
}

/// What to do with an address that has this reason; null for a reason this version does not know.
string reasonAction(const(char)[] reason)
{
    return groupOf(reasonsByAction, reason);
}

/// The free test address that answers this reason.
string sandboxAddress(const(char)[] reason)
{
    return (reason ~ "@" ~ sandboxDomain).idup;
}

/// A status or an action with its reasons.
struct Group
{
    string name;
    string[] reasons;
}

///
immutable Group[] reasonsByStatus = [
    Group("valid", [
        "accepted", "alias", "normalized", "low_engagement", "high_engagement", "trusted_catch_all",
        "ai_agent", "role_account", "abuse_linked", "suppressed", "trap_pattern", "spamtrap", "complainer",
    ]),
    Group("invalid", [
        "no_mailbox", "no_inbound_mail", "invalid_syntax", "likely_typo", "no_dns", "mailbox_full",
        "unroutable", "unspecified",
    ]),
    Group("catch_all", [
        "catch_all", "role_catch_all", "forwarding_domain",
    ]),
    Group("unknown", [
        "server_unavailable", "temporary_error", "greylisted", "anti_spam_block", "timeout", "internal_error",
    ]),
    Group("disposable", [
        "disposable",
    ]),
];

private immutable Group[] reasonsByAction = [
    Group("send", [
        "accepted", "alias", "normalized", "high_engagement", "trusted_catch_all",
    ]),
    Group("send_with_caution", [
        "low_engagement", "ai_agent", "role_account", "catch_all", "role_catch_all", "forwarding_domain",
    ]),
    Group("remove", [
        "abuse_linked", "suppressed", "trap_pattern", "spamtrap", "complainer", "no_mailbox",
        "no_inbound_mail", "invalid_syntax", "likely_typo", "no_dns", "mailbox_full", "unroutable",
        "unspecified", "disposable",
    ]),
    Group("retry_later", [
        "server_unavailable", "temporary_error", "greylisted", "anti_spam_block", "timeout", "internal_error",
    ]),
];

private string groupOf(immutable Group[] groups, const(char)[] reason)
{
    foreach (group; groups)
    {
        if (group.reasons.canFind(reason))
            return group.name;
    }
    return null;
}
