BEGIN;

ALTER TABLE public.memory_retrieval
    DROP CONSTRAINT IF EXISTS memory_retrieval_retrieval_method_check;

ALTER TABLE public.memory_retrieval
    ADD CONSTRAINT memory_retrieval_retrieval_method_check
    CHECK (
        retrieval_method IN (
            'EXACT',
            'STRUCTURED',
            'VECTOR',
            'NORMALIZED_PATH_V2',
            'STRUCTURED_PATH_V2'
        )
    );

INSERT INTO public.schema_migration (version, description)
VALUES (12, 'Allow PATH_V2 memory retrieval provenance methods')
ON CONFLICT (version) DO NOTHING;

COMMIT;
