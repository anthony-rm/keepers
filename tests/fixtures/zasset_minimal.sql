-- Fixture: deliberately impoverished schema. Most optional columns are absent
-- so the reader's graceful-degradation path is exercised: kind must be
-- inferred from the filename / uniform type, GPS and burst data are simply
-- unavailable, and there is no companion table at all.

CREATE TABLE ZASSET (
    Z_PK INTEGER PRIMARY KEY,
    ZUUID VARCHAR,
    ZDATECREATED TIMESTAMP,
    ZKIND INTEGER,
    ZFILENAME VARCHAR
);