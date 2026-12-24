INSERT INTO COMMON.ADMIN.CLIENT_CVE_RANGES
    (CLIENT_ID, CVE_ID, AFFECTED_FROM, FIXED_IN, SEVERITY, PUBLISHED_ON, SUMMARY, REFERENCE_URL)
VALUES
    -- 3.x line: no 3.x fix exists; FIXED_IN uses the 4.x fix (4.7.3)
    ('PythonConnector', 'CVE-2026-86600', '3.14.1', '4.7.3', 'High', '2026-09-08', 'WORKLOAD_IDENTITY auth sends cloud workload-identity token before validating the login host is a Snowflake endpoint (token capture/replay); no 3.x fix', 'https://nvd.nist.gov/vuln/detail/CVE-2026-86600'),
    -- 4.x line
    ('PythonConnector', 'CVE-2026-86600', '4.0.0', '4.7.3', 'High', '2026-09-08', 'WORKLOAD_IDENTITY auth sends cloud workload-identity token before validating the login host is a Snowflake endpoint (token capture/replay)', 'https://nvd.nist.gov/vuln/detail/CVE-2026-86600');
    -- 5.x: no row; sources don't mention Universal Core (REVIEW)
