import { expect, test } from "vitest";
import { cartFollowups, followupSummary } from "./followups";

const email = (stepPosition: number, state: string, extra: Record<string, string | null> = {}) => ({
  id: `e${stepPosition}`, stepPosition, subject: "s", state, cancelReason: null, sendAt: `2026-11-0${stepPosition}T10:00:00Z`,
  sentAt: null, deliveredAt: null, openedAt: null, clickedAt: null, bouncedAt: null, ...extra,
});
const sent = (createdAt: string, note: string | null = null) =>
  ({ id: createdAt, action: "marked_sent", note, actorName: "Op", createdAt });

test("emails in step order and WhatsApp models missing", () => {
  const f = cartFollowups({
    emails: [email(2, "scheduled"), email(1, "sent", { sentAt: "2026-11-06T23:42:01Z" })],
    actions: [],
  });
  expect(f.map((s) => [s.label, s.status, s.at])).toEqual([
    ["E-mail 1", "sent", "2026-11-06T23:42:01Z"],
    ["E-mail 2", "scheduled", "2026-11-02T10:00:00Z"],
    ["WhatsApp Modelo 1", "missing", null],
    ["WhatsApp Modelo 2", "missing", null],
  ]);
});

test("WhatsApp uses the model note, and old sends without note count in order", () => {
  const f = cartFollowups({ emails: [], actions: [sent("2026-11-07T10:00:00Z", "Modelo 2")] });
  expect(f.map((s) => s.status)).toEqual(["missing", "sent"]);
  const old = cartFollowups({ emails: [], actions: [sent("2026-11-08T10:00:00Z"), sent("2026-11-07T10:00:00Z")] });
  expect(old.map((s) => s.at)).toEqual(["2026-11-07T10:00:00Z", "2026-11-08T10:00:00Z"]);
});

test("cancelled email keeps its reason", () => {
  const [e] = cartFollowups({ emails: [email(3, "cancelled", { cancelReason: "converted" })], actions: [] });
  expect(e).toMatchObject({ status: "cancelled", cancelReason: "converted" });
});

test("summary for the list", () => {
  expect(followupSummary({ emailsSent: 1, emailsTotal: 3, whatsappSent: 0 })).toBe("E-mail 1/3 · WhatsApp 0/2");
  expect(followupSummary({ emailsSent: 0, emailsTotal: 0, whatsappSent: 3 })).toBe("Sem e-mail · WhatsApp 2/2");
});
