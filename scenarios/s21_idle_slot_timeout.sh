#!/usr/bin/env bash
# s21 (0.8.0): an inactive slot that idle_replication_slot_timeout will invalidate. PostgreSQL 18 added
# the setting: a slot inactive for longer than it is invalidated at the first checkpoint after that,
# physical and logical alike, whatever max_slot_wal_keep_size says. The date is fixed, inactive_since
# plus the timeout, so it is a class 2 date with no samples needed. 0 (the default) turns it off, and 14
# to 17 have no such setting: there the slot is the disk-bound "not established" row of s8.
. "$(dirname "$0")/lib.sh"
setup_schema
use_extension || skip "pg_limit_runway is not installed on this server"
psql_q -c "SELECT pg_create_physical_replication_slot('lr_scen_idle', true)" >/dev/null

if [ "$VER" -lt 180000 ]; then
    say "idle_replication_slot_timeout does not exist before PostgreSQL 18"
    assert_true "the setting is absent on this major" "$(val "SELECT count(*) = 0 FROM pg_settings WHERE name = 'idle_replication_slot_timeout'")"
    assert_finding lr_scen_idle 'not established' '' '%the limit is the disk holding pg_wal%' '' 5
    say "expected finding"
    note "before 18 nothing invalidates an idle slot by time: the disk is the limit, as in s8."
    exit 0
fi

say "part 1: the default, 0, turns the timeout off ($(val "SHOW idle_replication_slot_timeout"))"
assert_finding lr_scen_idle 'not established' '' '%nothing invalidates it%' '' 5

say "part 2: idle_replication_slot_timeout = 1h"
psql_q -c "ALTER SYSTEM SET idle_replication_slot_timeout = '1h'" -c "SELECT pg_reload_conf()" >/dev/null
wait_for "current_setting('idle_replication_slot_timeout') = '1h'" 10 "the reload"
finding lr_scen_idle
assert_true "the slot is inactive, with inactive_since set" "$(val "SELECT NOT active AND inactive_since IS NOT NULL FROM pg_replication_slots WHERE slot_name = 'lr_scen_idle'")"
assert_true "the finding's date is inactive_since plus one hour" "$(val "SELECT f.until_date = s.inactive_since + interval '1 hour' FROM limit_runway_findings() f JOIN pg_replication_slots s ON s.slot_name = f.object WHERE f.object = 'lr_scen_idle'")"
assert_finding lr_scen_idle date '%the disk holding pg_wal%' '' '%is invalidated by idle_replication_slot_timeout (1h) at the first checkpoint after%' 2

say "part 3: idle_replication_slot_timeout = 1s, so the slot is already past it"
psql_q -c "ALTER SYSTEM SET idle_replication_slot_timeout = '1s'" -c "SELECT pg_reload_conf()" >/dev/null
wait_for "current_setting('idle_replication_slot_timeout') = '1s'" 10 "the reload"
wait_for "(SELECT now() - inactive_since > interval '1 second' FROM pg_replication_slots WHERE slot_name = 'lr_scen_idle')" 10 "the slot to pass the timeout"
assert_true "past the timeout, the slot is not invalidated until a checkpoint" "$(val "SELECT wal_status <> 'lost' FROM pg_replication_slots WHERE slot_name = 'lr_scen_idle'")"
assert_finding lr_scen_idle 'about to be invalidated' '' '' '%past idle_replication_slot_timeout%the next checkpoint invalidates it' 1

say "part 4: a checkpoint"
psql_q -c "CHECKPOINT" >/dev/null
note "after CHECKPOINT: $(val "SELECT wal_status || ', ' || coalesce(invalidation_reason, 'no reason') FROM pg_replication_slots WHERE slot_name = 'lr_scen_idle'")"
assert_true "the checkpoint invalidated it, wal_status lost, invalidation_reason idle_timeout" "$(val "SELECT wal_status = 'lost' AND invalidation_reason = 'idle_timeout' FROM pg_replication_slots WHERE slot_name = 'lr_scen_idle'")"
assert_finding lr_scen_idle invalidated 'invalidation_reason is idle_timeout' '' '%must be rebuilt%' 1
psql_q -c "ALTER SYSTEM RESET idle_replication_slot_timeout" -c "SELECT pg_reload_conf()" >/dev/null
say "expected finding"
note "an inactive slot gets the date idle_replication_slot_timeout gives it, inactive_since plus the"
note "timeout; past it, the next checkpoint invalidates it, and then it says why it was invalidated."
