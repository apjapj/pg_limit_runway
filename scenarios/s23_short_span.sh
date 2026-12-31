#!/usr/bin/env bash
# s23 (0.9.0): a rate from too little history. In 0.8.0 two samples a couple of seconds apart gave a
# projected date, and a fast-moving pair dated the limit "tomorrow"; the alerts ranked it under a day.
#   s23_jobs.id: MAXVALUE 1000, sampled at 700 and two seconds later at 720 calls used: 20 calls in two
#                seconds reads as 864000 a day. No date until the samples span limit_runway.min_span
#                (default 1 day); the finding goes by the share used, and says when its first date can come.
#                Then a third sample laid a day further back gives the date from a real day of history.
. "$(dirname "$0")/lib.sh"
setup_schema
use_extension || skip "pg_limit_runway is not installed on this server"
take_base
psql_q -c "CREATE SEQUENCE $SCHEMA.s23_jobs_seq AS int MAXVALUE 1000" \
       -c "CREATE TABLE $SCHEMA.s23_jobs (id int PRIMARY KEY DEFAULT nextval('$SCHEMA.s23_jobs_seq'))" \
       -c "ALTER SEQUENCE $SCHEMA.s23_jobs_seq OWNED BY $SCHEMA.s23_jobs.id" >/dev/null

say "two samples, two seconds apart"
psql_q -c "SELECT setval('$SCHEMA.s23_jobs_seq', 700)" >/dev/null; note "two seconds back: $(sample_at '2 seconds') limit(s) sampled"
psql_q -c "SELECT setval('$SCHEMA.s23_jobs_seq', 720)" >/dev/null; note "now:              $(sample_at '0') limit(s) sampled"
psql -X -P pager=off -c "
SELECT samples, round(rate_7d) AS per_day_7d, span_7d, min_span, until_7d IS NULL AS no_date
  FROM limit_runway_projection('sequence', '$SCHEMA.s23_jobs.id')"
finding "$SCHEMA.s23_%"

say "checks"
assert_true "the slope so far is 20 calls in 2 seconds, 864000 a day" "$(val "SELECT round(rate_7d) = 864000 FROM limit_runway_projection('sequence', '$SCHEMA.s23_jobs.id')")"
assert_true "but it spans 2 seconds, under the 1-day minimum, so it gives no date" "$(val "SELECT span_7d = interval '2 seconds' AND until_7d IS NULL AND until_24h IS NULL FROM limit_runway_projection('sequence', '$SCHEMA.s23_jobs.id')")"
assert_true "limit_runway_rate() says 'too short' and has no date either" "$(val "SELECT rate_source = 'too short' AND until_date IS NULL FROM limit_runway_rate('sequence', '$SCHEMA.s23_jobs.id')")"
assert_finding $SCHEMA.s23_jobs.id 'no rate yet' '' '' '280 of 1000 values left%2 samples over 00:00:02 so far, and a date needs samples over at least 1 day (limit_runway.min_span): the first date from about%' 3
assert_true "the alert goes by the share used, 72%: urgency 4 (schedule), not 6 (under a day)" "$(val "SELECT limit_runway_urgency(rank_class, until_date, used_fraction, '30 days') = 4 FROM limit_runway_findings() WHERE object = '$SCHEMA.s23_jobs.id'")"
assert_true "no rate_span without a date" "$(val "SELECT rate_span IS NULL FROM limit_runway_findings() WHERE object = '$SCHEMA.s23_jobs.id'")"

say "a third sample, a day before the first"
psql_q -c "INSERT INTO limit_runway_history (sampled_at, kind, object, position, limit_value, epoch)
     VALUES ('$BASE'::timestamptz - interval '1 day 2 seconds', 'sequence', '$SCHEMA.s23_jobs.id', 600, 1000, 0)" >/dev/null
note "laid down at 600 calls used, a day and two seconds back"
finding "$SCHEMA.s23_%"
assert_true "now the 7-day slope spans a day and 2 seconds: 120 calls, about 120 a day" "$(val "SELECT span_7d = interval '1 day 2 seconds' AND round(rate_7d) = 120 FROM limit_runway_projection('sequence', '$SCHEMA.s23_jobs.id')")"
assert_finding $SCHEMA.s23_jobs.id projected '%failed inserts included%' '' '280 of 1000 values left%at 120 per day, from 3 samples over 1 day, it runs out about%' 2
assert_true "and the finding carries the span behind its date" "$(val "SELECT rate_span = interval '1 day 2 seconds' FROM limit_runway_findings() WHERE object = '$SCHEMA.s23_jobs.id'")"
say "expected finding"
note "s23_jobs.id: no date from two seconds of samples, ranked by the share used; with a day of history,"
note "projected about two and a third days out, with the span behind the date in rate_span."
