/// What a call throws. No text here ever holds your key or an address: a wrong argument is named, never repeated.
module email_validation.errors;

import std.conv : to;
import std.typecons : Nullable;

/// Every failed call throws one of the classes below, all of this family.
class EmailValidationException : Exception
{
    /// The HTTP status; 0 when no answer came.
    const int status;
    /// The API's error code (`errorCodes`), or one of the SDK's own (`clientErrorCodes`).
    const string code;
    /// The API's words. They may change: branch on the class or on `code`.
    const string apiMessage;
    /// Name it when you write to support; null when there is none.
    const string requestId;
    /// Whole seconds, when the answer said how long to wait.
    const Nullable!long retryAfter;
    /// The Content-Range header of a 416.
    package const string contentRange;

    package this(string kind, Failure failure)
    {
        status = failure.status;
        code = failure.code;
        apiMessage = failure.message;
        requestId = failure.requestId;
        retryAfter = failure.retryAfter;
        contentRange = failure.contentRange;
        super(kind ~ " (status " ~ failure.status.to!string ~ ", code " ~ failure.code
                ~ (failure.requestId.length ? ", request id " ~ failure.requestId : "") ~ "): " ~ failure.message);
    }
}

package struct Failure
{
    int status;
    string code;
    string message;
    string requestId;
    Nullable!long retryAfter;
    string contentRange;
}

private mixin template Kind(string name)
{
    package this(Failure failure)
    {
        super(name, failure);
    }
}

/// 400, 411, 413 and any other 4xx; status 0: a malformed job id, and nothing was sent.
class InvalidRequestException : EmailValidationException
{
    mixin Kind!"invalid_request_error";
}

/// 401: the key is wrong or was revoked.
class AuthenticationException : EmailValidationException
{
    mixin Kind!"authentication_error";
}

/// 402: nothing was charged.
class InsufficientCreditsException : EmailValidationException
{
    mixin Kind!"insufficient_credits_error";
}

/// 403: the key may not do this.
class PermissionDeniedException : EmailValidationException
{
    mixin Kind!"permission_denied_error";
}

/// 404.
class NotFoundException : EmailValidationException
{
    mixin Kind!"not_found_error";
}

/// 409: the job is not in a state for this.
class ConflictException : EmailValidationException
{
    mixin Kind!"conflict_error";
}

/// 429.
class RateLimitException : EmailValidationException
{
    mixin Kind!"rate_limit_error";
}

/// 503.
class ServiceUnavailableException : EmailValidationException
{
    mixin Kind!"service_unavailable_error";
}

/// 500, any other 5xx, and a redirect, which is never followed.
class ServerException : EmailValidationException
{
    mixin Kind!"server_error";
}

/// No answer: the code is `connection_error` or `timeout`.
class ConnectionException : EmailValidationException
{
    mixin Kind!"connection_error";
}

/// A 2xx answer that is not what the API sends: the code is `unexpected_response`.
class UnexpectedResponseException : EmailValidationException
{
    mixin Kind!"email_validation_error";
}

/// An argument that cannot be right. Nothing was sent. The text never repeats the value, which could be a key.
class ArgumentException : Exception
{
    package this(string message)
    {
        super(message);
    }
}

/// A webhook delivery that is not to be trusted.
class WebhookVerificationException : Exception
{
    package this(string message)
    {
        super(message);
    }
}

package void demand(bool right, string message)
{
    if (!right)
        throw new ArgumentException(message);
}

package EmailValidationException exceptionOf(Failure failure)
{
    switch (failure.status)
    {
    case 401:
        return new AuthenticationException(failure);
    case 402:
        return new InsufficientCreditsException(failure);
    case 403:
        return new PermissionDeniedException(failure);
    case 404:
        return new NotFoundException(failure);
    case 409:
        return new ConflictException(failure);
    case 429:
        return new RateLimitException(failure);
    case 503:
        return new ServiceUnavailableException(failure);
    default:
        return failure.status >= 400 && failure.status < 500
            ? new InvalidRequestException(failure) : new ServerException(failure);
    }
}

package ConnectionException connectionFailure(bool timedOut)
{
    return new ConnectionException(timedOut
            ? Failure(0, "timeout", "The request timed out.")
            : Failure(0, "connection_error", "The API could not be reached."));
}
