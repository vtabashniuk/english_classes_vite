BEGIN TRANSACTION
    ISOLATION LEVEL REPEATABLE READ
    READ ONLY;

DO $guard$
BEGIN
    IF current_setting('transaction_read_only') <> 'on' THEN
        RAISE EXCEPTION 'STOP: transaction is not read-only';
    END IF;

    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'STOP: unexpected database role';
    END IF;

    IF current_database() <> 'postgres' THEN
        RAISE EXCEPTION 'STOP: unexpected database';
    END IF;

    IF to_regnamespace('crm_private') IS NULL THEN
        RAISE EXCEPTION 'STOP: crm_private schema missing';
    END IF;
END
$guard$;

SELECT jsonb_build_object(

    'captured_at',
    now(),

    'database',
    jsonb_build_object(
        'name', current_database(),
        'server_version',
            current_setting('server_version'),
        'timezone',
            current_setting('TimeZone'),
        'read_only',
            current_setting('transaction_read_only'),
        'isolation_level',
            current_setting('transaction_isolation')
    ),

    'migration_history',
    (
        SELECT jsonb_build_object(
            'count', count(*),
            'latest_version', max(version),
            'fingerprint',
                md5(
                    COALESCE(
                        jsonb_agg(
                            to_jsonb(m)
                            ORDER BY version
                        )::text,
                        '[]'
                    )
                ),
            'insert_statements',
                COALESCE(
                    jsonb_agg(
                        format(
                            'INSERT INTO supabase_migrations.schema_migrations (version, statements, name) VALUES (%L, %L::text[], %L);',
                            version,
                            statements::text,
                            name
                        )
                        ORDER BY version
                    ),
                    '[]'::jsonb
                )
        )
        FROM supabase_migrations.schema_migrations m
    ),

    'extensions',
    (
        SELECT jsonb_agg(
            jsonb_build_object(
                'name', e.extname,
                'version', e.extversion,
                'schema', n.nspname
            )
            ORDER BY e.extname
        )
        FROM pg_extension e
        JOIN pg_namespace n
            ON n.oid = e.extnamespace
    ),

    'cron',
    jsonb_build_object(
        'timezone',
            current_setting('cron.timezone', true),
        'jobs',
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'jobid', jobid,
                    'jobname', jobname,
                    'schedule', schedule,
                    'active', active,
                    'database', database,
                    'username', username,
                    'command',
                    CASE
                        WHEN command IN (
                            'select public.process_lesson_outcome_automation();',
                            'select public.process_recurring_series_horizons();',
                            'select public.expire_pending_lesson_reschedule_requests();',
                            'select public.dispatch_due_assignment_reminders();',
                            'delete from public.notifications where created_at < now() - interval ''30 days'''
                        )
                        THEN command
                        ELSE NULL
                    END
                )
                ORDER BY jobname
            )
            FROM cron.job
        ), '[]'::jsonb)
    ),

    'storage',
    jsonb_build_object(
        'bucket_count',
            (SELECT count(*) FROM storage.buckets),
        'object_count',
            (SELECT count(*) FROM storage.objects),
        'buckets',
            COALESCE((
                SELECT jsonb_agg(
                    jsonb_build_object(
                        'id', b.id,
                        'name', b.name,
                        'public', b.public,
                        'file_size_limit', b.file_size_limit,
                        'allowed_mime_types',
                            b.allowed_mime_types,
                        'object_count', (
                            SELECT count(*)
                            FROM storage.objects o
                            WHERE o.bucket_id = b.id
                        )
                    )
                    ORDER BY b.id
                )
                FROM storage.buckets b
            ), '[]'::jsonb),
        'policies',
            COALESCE((
                SELECT jsonb_agg(
                    to_jsonb(p)
                    ORDER BY tablename, policyname
                )
                FROM pg_policies p
                WHERE schemaname = 'storage'
            ), '[]'::jsonb)
    ),

    'security',
    jsonb_build_object(

        'schemas',
        (
            SELECT jsonb_agg(
                jsonb_build_object(
                    'schema', nspname,
                    'owner', pg_get_userbyid(nspowner),
                    'acl', nspacl
                )
                ORDER BY nspname
            )
            FROM pg_namespace
            WHERE nspname IN (
                'public', 'auth', 'crm_private'
            )
        ),

        'relations',
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'schema', n.nspname,
                    'name', c.relname,
                    'kind', c.relkind,
                    'owner', pg_get_userbyid(c.relowner),
                    'acl', c.relacl,
                    'rls_enabled', c.relrowsecurity,
                    'rls_forced', c.relforcerowsecurity
                )
                ORDER BY n.nspname, c.relname
            )
            FROM pg_class c
            JOIN pg_namespace n
                ON n.oid = c.relnamespace
            WHERE n.nspname IN (
                'public', 'auth', 'crm_private'
            )
              AND c.relkind IN ('r', 'p', 'v', 'm', 'S', 'f')
        ), '[]'::jsonb),

        'column_privileges',
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'schema', n.nspname,
                    'relation', c.relname,
                    'column', a.attname,
                    'acl', a.attacl
                )
                ORDER BY n.nspname, c.relname, a.attnum
            )
            FROM pg_attribute a
            JOIN pg_class c
                ON c.oid = a.attrelid
            JOIN pg_namespace n
                ON n.oid = c.relnamespace
            WHERE n.nspname IN (
                'public', 'auth', 'crm_private'
            )
              AND a.attnum > 0
              AND NOT a.attisdropped
              AND a.attacl IS NOT NULL
        ), '[]'::jsonb),

        'routines',
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'schema', n.nspname,
                    'name', p.proname,
                    'arguments',
                        pg_get_function_identity_arguments(p.oid),
                    'kind', p.prokind,
                    'owner', pg_get_userbyid(p.proowner),
                    'security_definer', p.prosecdef,
                    'settings', p.proconfig,
                    'acl', p.proacl
                )
                ORDER BY n.nspname, p.proname,
                    pg_get_function_identity_arguments(p.oid)
            )
            FROM pg_proc p
            JOIN pg_namespace n
                ON n.oid = p.pronamespace
            WHERE n.nspname IN (
                'public', 'auth', 'crm_private'
            )
        ), '[]'::jsonb),

        'types',
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'schema', n.nspname,
                    'name', t.typname,
                    'kind', t.typtype,
                    'owner', pg_get_userbyid(t.typowner),
                    'acl', t.typacl
                )
                ORDER BY n.nspname, t.typname
            )
            FROM pg_type t
            JOIN pg_namespace n
                ON n.oid = t.typnamespace
            WHERE n.nspname IN (
                'public', 'auth', 'crm_private'
            )
        ), '[]'::jsonb),

        'rls_policies',
        COALESCE((
            SELECT jsonb_agg(
                to_jsonb(p)
                ORDER BY schemaname, tablename, policyname
            )
            FROM pg_policies p
            WHERE schemaname IN (
                'public', 'auth', 'crm_private'
            )
        ), '[]'::jsonb),

        'default_privileges',
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'owner',
                        pg_get_userbyid(d.defaclrole),
                    'schema', n.nspname,
                    'object_type', d.defaclobjtype,
                    'acl', d.defaclacl
                )
                ORDER BY d.defaclrole,
                    d.defaclnamespace,
                    d.defaclobjtype
            )
            FROM pg_default_acl d
            LEFT JOIN pg_namespace n
                ON n.oid = d.defaclnamespace
        ), '[]'::jsonb)

    )

);

ROLLBACK;
