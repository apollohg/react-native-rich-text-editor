export function isPlainRecord(
    value: unknown,
): value is Record<string, unknown> {
    return value != null && typeof value === 'object' && !Array.isArray(value);
}

export function parseJsonObject(json: string): Record<string, unknown> | null {
    let parsed: unknown;

    try {
        parsed = JSON.parse(json);
    } catch (error) {
        if (error instanceof SyntaxError) {
            return null;
        }

        throw error;
    }

    return isPlainRecord(parsed) ? parsed : null;
}
