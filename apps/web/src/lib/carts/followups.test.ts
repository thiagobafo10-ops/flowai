import { describe, expect, it, test } from "vitest";
import { cartFollowups, followupChips, model2Timing } from "./followups";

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

test("WhatsApp sent keeps the send id for undo", () => {
  const f = cartFollowups({ emails: [], actions: [sent("2026-11-07T10:00:00Z", "Modelo 1")] });
  expect(f[0]).toMatchObject({ status: "sent", template: 1, sentId: "2026-11-07T10:00:00Z" });
  expect(f[1]).toMatchObject({ status: "missing", template: 2, sentId: undefined });
});

test("chips for the list", () => {
  expect(followupChips({ emails: [{ position: 1, state: "sent" }, { position: 2, state: "cancelled" }], whatsappSent: [2] })).toEqual([
    { label: "E-mail 1", status: "sent" }, { label: "E-mail 2", status: "cancelled" },
    { label: "WA 1", status: "missing" }, { label: "WA 2", status: "sent" },
  ]);
});

describe("model2Timing", () => {
  const abandoned = "2026-12-01T10:00:00Z";
  const at = (iso: string) => Date.parse(iso);
  it("is null without a date", () => expect(model2Timing(null, at("2026-12-03T10:00:00Z"))).toBeNull());
  it("waits until 24 h after abandonment", () => {
    expect(model2Timing(abandoned, at("2026-12-02T04:30:00Z"))).toEqual({ due: false, text: "libera em 6h" });
    expect(model2Timing(abandoned, at("2026-12-02T09:59:00Z"))).toEqual({ due: false, text: "libera em 1h" });
  });
  it("is due from 24 h on", () => {
    expect(model2Timing(abandoned, at("2026-12-02T10:00:00Z"))).toEqual({ due: true, text: "liberado agora" });
    expect(model2Timing(abandoned, at("2026-12-02T15:20:00Z"))).toEqual({ due: true, text: "liberado há 5h" });
    expect(model2Timing(abandoned, at("2026-12-04T10:00:00Z"))).toEqual({ due: true, text: "liberado há 2 dias" });
  });
});
