-- ci/replication-standby.sql: read-only checks on the physical standby.
--
-- The replication executor runs this with psql -f on the standby. The entry server has a sequence,
-- an int4 foreign key, a time partition and a physical replication slot. This probe proves that the
-- replicated catalog findings can be read on the standby, that sampling refuses there, and that the
-- primary-only runtime values do not appear.
\set ON_ERROR_STOP on

DO $$
DECLARE
    missing text;
    n       bigint;
    seq     record;
    fk      record;
    part    record;
BEGIN
    IF NOT (SELECT pg_is_in_recovery()) THEN
        RAISE EXCEPTION 'the probe is not on a standby';
    END IF;

    FOREACH missing IN ARRAY ARRAY[
        'public.limit_runway',
        'public.limit_runway_history',
        'public.limit_runway_alert'
    ] LOOP
        IF to_regclass(missing) IS NULL THEN
            RAISE EXCEPTION 'relation % is missing on the standby', missing;
        END IF;
    END LOOP;

    FOREACH missing IN ARRAY ARRAY[
        'public.limit_runway_findings(numeric,interval)',
        'public.limit_runway_text(numeric,interval)',
        'public.limit_runway_sample(timestamptz)',
        'public.limit_runway_command(numeric)',
        'public.limit_runway_sequences()',
        'public.limit_runway_unwatched()'
    ] LOOP
        IF to_regprocedure(missing) IS NULL THEN
            RAISE EXCEPTION 'function % is missing on the standby', missing;
        END IF;
    END LOOP;

    -- Catalog findings are readable on the standby.
    SELECT * INTO seq
      FROM public.limit_runway_findings(0, interval '10 years')
     WHERE kind = 'sequence'
       AND object LIKE 'public.limit_runway_replication_seq.%'
     LIMIT 1;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'the sequence finding is missing on the standby';
    END IF;
    IF seq.current_value IS NULL OR seq.limit_value IS NULL THEN
        RAISE EXCEPTION 'the sequence finding has no current value or limit on the standby';
    END IF;
    IF seq.until_date IS NOT NULL THEN
        RAISE EXCEPTION 'a standby sequence finding has a projected date; the rate is primary-only';
    END IF;

    SELECT * INTO fk
      FROM public.limit_runway_findings(0, interval '10 years')
     WHERE kind = 'foreign key'
       AND object = 'public.limit_runway_replication_child.pid'
     LIMIT 1;
    IF NOT FOUND OR fk.current_value IS NULL THEN
        RAISE EXCEPTION 'the int4 foreign-key finding is missing on the standby';
    END IF;

    SELECT * INTO part
      FROM public.limit_runway_findings(0, interval '10 years')
     WHERE kind = 'partition'
       AND object = 'public.limit_runway_replication_part'
     LIMIT 1;
    IF NOT FOUND OR part.until_date IS NULL THEN
        RAISE EXCEPTION 'the time-partition finding is missing on the standby';
    END IF;

    SELECT count(*) INTO n
      FROM public.limit_runway_text(0, interval '10 years');
    IF n < 3 THEN
        RAISE EXCEPTION 'the standby text reader returned % line(s), expected at least 3', n;
    END IF;

    -- Sampling writes history, so it must refuse on a standby. This is what makes history, rates
    -- and projected dates primary-only.
    BEGIN
        PERFORM public.limit_runway_sample();
        RAISE EXCEPTION 'limit_runway_sample() wrote on a standby';
    EXCEPTION WHEN read_only_sql_transaction THEN
        NULL;
    END;

    -- A physical slot created on the primary is not in the standby's slot view or findings.
    IF EXISTS (
        SELECT 1 FROM pg_replication_slots WHERE slot_name = 'limit_runway_probe_slot'
    ) THEN
        RAISE EXCEPTION 'the primary slot is visible on the standby';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.limit_runway_findings(0, interval '10 years')
         WHERE kind = 'replication slot' AND object = 'limit_runway_probe_slot'
    ) THEN
        RAISE EXCEPTION 'the standby reported the primary replication slot';
    END IF;
END
$$;

SELECT format('standby probes ok: %s sequence, %s foreign key, %s partition; sample refused; primary slot hidden',
              (SELECT count(*) FROM public.limit_runway_findings(0, interval '10 years')
                WHERE kind = 'sequence' AND object LIKE 'public.limit_runway_replication_seq.%'),
              (SELECT count(*) FROM public.limit_runway_findings(0, interval '10 years')
                WHERE kind = 'foreign key' AND object = 'public.limit_runway_replication_child.pid'),
              (SELECT count(*) FROM public.limit_runway_findings(0, interval '10 years')
                WHERE kind = 'partition' AND object = 'public.limit_runway_replication_part'));
