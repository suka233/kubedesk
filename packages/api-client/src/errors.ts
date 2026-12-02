/** Every failure from the client is an `ApiError`, including network failures (`status` 0). */
export class ApiError extends Error {
  readonly code: string;
  readonly status: number;

  constructor(code: string, message: string, status: number) {
    super(message);
    this.name = "ApiError";
    this.code = code;
    this.status = status;
  }
}

export function isApiError(value: unknown): value is ApiError {
  return value instanceof ApiError;
}

/** Builds an `ApiError` from a non-2xx response, tolerating bodies that are not the standard envelope. */
export async function errorFromResponse(response: Response): Promise<ApiError> {
  let code = `http_${response.status}`;
  let message = response.statusText || `HTTP ${response.status}`;
  try {
    const body: unknown = await response.json();
    const envelope = (body as { error?: { code?: unknown; message?: unknown } } | null)?.error;
    if (typeof envelope?.code === "string") code = envelope.code;
    if (typeof envelope?.message === "string") message = envelope.message;
  } catch {
    // Not JSON: keep the status-derived defaults.
  }
  return new ApiError(code, message, response.status);
}
