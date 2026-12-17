/** Type surface used by the MCP build for the generated OpenClaw envelope module. — GPT-6.3 Astra */
export const DEFAULT_TTL_SECONDS: number;
export function isSafeMessageId(id: unknown): id is string;
export function isExpired(message: { timestamp: string | number; ttl?: number },
  nowMs?: number, defaultTtl?: number): boolean;
