import { translate } from "@/services/i18n";
import { request, requestResponse } from "./api";

export interface PolicyMember {
  nodeKey: string;
  name: string;
  ipv4?: string;
  ipv6?: string;
  tags?: string[];
  routes?: string[];
}

export interface PolicyRule {
  action: string;
  proto?: string;
  src: string[];
  dst: string[];
}

export interface PolicyACL {
  acls?: PolicyRule[];
  groups?: Record<string, string[]>;
  hosts?: Record<string, string>;
}

export interface PolicyDiff {
  added?: PolicyMember[];
  removed?: PolicyMember[];
  changed?: { member: PolicyMember; fields: string[] }[];
  rulesBefore: number;
  rulesAfter: number;
  rulesSame: boolean;
  dnsChanged: boolean;
  stunChanged: boolean;
}

export interface PolicyReview {
  rules?: (PolicyRule & { ports: string })[];
  diff?: PolicyDiff;
  issues?: { level: string; message: string }[];
}

export interface PolicyAnalysis extends PolicyReview {
  valid: boolean;
  baseStale: boolean;
}

export interface PolicyDraftSummary {
  id: string;
  name: string;
  note?: string;
  baseVersion: number;
  baseStale: boolean;
  valid: boolean;
  members: number;
  aclRules: number;
  updatedAt: string;
}

export interface PolicyDraft {
  draft: Pick<
    PolicyDraftSummary,
    "id" | "name" | "note" | "baseVersion" | "updatedAt"
  > & {
    policy: { members: PolicyMember[]; acl: PolicyACL };
  };
  analysis: PolicyAnalysis;
  policyJSON: string;
}

interface PolicyAuthorization {
  version: string;
  expiresAt: string;
  expired: boolean;
}

export interface PolicyPublication extends PolicyAuthorization {
  publishedAt: string;
  active: boolean;
  members: number;
  rules: number;
}

export interface PublicationPreview extends PolicyReview {
  valid: boolean;
  idempotent: boolean;
  reason?: string;
  authorization?: PolicyAuthorization;
}

const policy = "/acktier/center/policy";
const draftPath = (id: string) => `${policy}/drafts/${encodeURIComponent(id)}`;
const revisionQuery = (updatedAt: string) =>
  `?revision=${encodeURIComponent(updatedAt)}`;
type DraftRef = Pick<PolicyDraftSummary, "id" | "updatedAt">;

function policyBody(source: string, fields?: object): string {
  const text = source.replace(/^\uFEFF/, "").trim();
  let parsed: unknown;
  try {
    parsed = JSON.parse(text);
  } catch {
    throw new Error(translate("请输入有效的 policy.json"));
  }
  if (
    !parsed ||
    typeof parsed !== "object" ||
    !("members" in parsed) ||
    !("acl" in parsed)
  ) {
    throw new Error(translate("请选择包含 members 和 acl 的完整 policy.json"));
  }
  if (
    Object.keys(parsed).some(
      (key) =>
        !["members", "acl", "dns", "stunAddr", "stunAltAddr"].includes(key),
    )
  ) {
    throw new Error(translate("policy.json 包含未知字段"));
  }
  // Keep the original JSON tokens. Member uint64 IDs can exceed Number.MAX_SAFE_INTEGER.
  return fields
    ? `{"policy":${text},${JSON.stringify(fields).slice(1)}`
    : `{"policy":${text}}`;
}

export const ackTierPolicyApi = {
  active: () =>
    request<
      PolicyReview & {
        hasActive: boolean;
        authorization?: PolicyAuthorization;
      }
    >(`${policy}/active`),
  drafts: () => request<PolicyDraftSummary[]>(`${policy}/drafts`),
  draft: (id: string) => request<PolicyDraft>(draftPath(id)),
  create: (name: string, note: string, fromActive: boolean, source?: string) =>
    request<PolicyDraft>(`${policy}/drafts`, {
      method: "POST",
      body:
        source === undefined
          ? JSON.stringify({ name, note, fromActive })
          : policyBody(source, { name, note }),
    }),
  validate: (source: string) =>
    request<PolicyAnalysis>(`${policy}/validate`, {
      method: "POST",
      body: policyBody(source),
    }),
  update: (
    draft: DraftRef,
    name: string,
    note: string,
    rebase: boolean,
    source: string,
  ) =>
    request<PolicyDraft>(draftPath(draft.id) + revisionQuery(draft.updatedAt), {
      method: "PUT",
      body: policyBody(source, { name, note, rebase }),
    }),
  delete: (draft: DraftRef) =>
    request<{ ok: boolean }>(
      draftPath(draft.id) + revisionQuery(draft.updatedAt),
      {
        method: "DELETE",
      },
    ),
  saveACL: (draft: DraftRef, acl: PolicyACL) =>
    request<PolicyDraft>(
      `${draftPath(draft.id)}/acl${revisionQuery(draft.updatedAt)}`,
      {
        method: "POST",
        body: JSON.stringify(acl),
      },
    ),
  addMember: (draft: DraftRef, member: PolicyMember) =>
    request<PolicyDraft>(
      `${draftPath(draft.id)}/members${revisionQuery(draft.updatedAt)}`,
      {
        method: "POST",
        body: JSON.stringify(member),
      },
    ),
  removeMember: (draft: DraftRef, key: string) =>
    request<PolicyDraft>(
      `${draftPath(draft.id)}/members/${encodeURIComponent(key)}${revisionQuery(draft.updatedAt)}`,
      {
        method: "DELETE",
      },
    ),
  exportDraft: async (draft: DraftRef) =>
    (
      await requestResponse(
        `${draftPath(draft.id)}/export${revisionQuery(draft.updatedAt)}`,
      )
    ).blob(),
  previewPublication: (body: string) =>
    request<PublicationPreview>(`${policy}/authorization/preview`, {
      method: "POST",
      body,
    }),
  publish: (body: string) =>
    request<{ version: string; idempotent: boolean }>(
      `${policy}/authorization`,
      {
        method: "POST",
        body,
      },
    ),
  history: () =>
    request<PolicyPublication[]>(`${policy}/authorization/history`),
  publication: (version: string) =>
    request<PolicyReview>(
      `${policy}/authorization/history/${encodeURIComponent(version)}`,
    ),
};
