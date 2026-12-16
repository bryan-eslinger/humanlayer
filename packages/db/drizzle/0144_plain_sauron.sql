CREATE TABLE "queue_operations" (
	"id" uuid PRIMARY KEY NOT NULL,
	"organization_id" uuid NOT NULL,
	"session_id" uuid NOT NULL,
	"payload_hash" text NOT NULL,
	"result" jsonb NOT NULL,
	"selected_message_id" uuid,
	"delivery_state" text DEFAULT 'none' NOT NULL,
	"created_at" bigint DEFAULT (extract(epoch from now()) * 1000)::bigint NOT NULL
);
--> statement-breakpoint
ALTER TABLE "queued_messages" ADD COLUMN "position" integer DEFAULT 0 NOT NULL;--> statement-breakpoint
ALTER TABLE "queue_operations" ADD CONSTRAINT "queue_operations_organization_id_organizations_id_fk" FOREIGN KEY ("organization_id") REFERENCES "public"."organizations"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "queue_operations" ADD CONSTRAINT "queue_operations_session_id_sessions_id_fk" FOREIGN KEY ("session_id") REFERENCES "public"."sessions"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
CREATE INDEX "queue_operations_org_session_idx" ON "queue_operations" USING btree ("organization_id","session_id");--> statement-breakpoint
CREATE INDEX "queue_operations_session_idx" ON "queue_operations" USING btree ("session_id");--> statement-breakpoint
CREATE UNIQUE INDEX "queue_operations_one_pending_selected_idx" ON "queue_operations" USING btree ("session_id") WHERE "queue_operations"."delivery_state" = 'pending';--> statement-breakpoint
CREATE INDEX "queued_messages_org_session_status_position_idx" ON "queued_messages" USING btree ("organization_id","session_id","status","position","id");