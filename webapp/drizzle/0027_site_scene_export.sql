ALTER TABLE "dialogue_scenario" ADD COLUMN "web_free" boolean DEFAULT false NOT NULL;
--> statement-breakpoint
ALTER TABLE "dialogue_scenario" ADD COLUMN "web_free_from" timestamp with time zone;
--> statement-breakpoint
ALTER TABLE "dialogue_scenario" ADD COLUMN "web_free_until" timestamp with time zone;
--> statement-breakpoint
ALTER TABLE "dialogue_scenario" ADD COLUMN "web_place" text;
--> statement-breakpoint
ALTER TABLE "dialogue_scenario" ADD COLUMN "web_situation" text;
--> statement-breakpoint
ALTER TABLE "dialogue_scenario" ADD COLUMN "token_glosses" jsonb;
--> statement-breakpoint
CREATE TABLE "jmdict_entry" (
	"id" integer PRIMARY KEY NOT NULL,
	"sequence" integer NOT NULL,
	"expression" text NOT NULL,
	"reading" text NOT NULL,
	"primary_reading" text,
	"glossary" text NOT NULL,
	"tags" text,
	"score" integer DEFAULT 0 NOT NULL
);
--> statement-breakpoint
CREATE INDEX "jmdict_entry_expression_idx" ON "jmdict_entry" ("expression");
--> statement-breakpoint
CREATE INDEX "jmdict_entry_reading_idx" ON "jmdict_entry" ("reading");
--> statement-breakpoint
CREATE INDEX "jmdict_entry_primary_reading_idx" ON "jmdict_entry" ("primary_reading");
