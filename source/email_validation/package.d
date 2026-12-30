/// The official D SDK for the email-validation.org API. `import email_validation;` gives you all of it.
module email_validation;

public import email_validation.bulk;
public import email_validation.client;
public import email_validation.curl_transport;
public import email_validation.errors;
public import email_validation.http;
public import email_validation.vocabulary;
public import email_validation.webhooks;
/// So that `30.seconds` works without another import.
public import core.time : days, Duration, hours, minutes, msecs, seconds;
