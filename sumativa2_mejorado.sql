
/* =========================================================
   Tabla y Sequencia (almacenamiento de errores)
   ========================================================= */
DROP SEQUENCE error_log_seq;
DROP TABLE ERROR_LOG;

CREATE TABLE ERROR_LOG (
    id            NUMBER(6),
    fecha_error   DATE,
    codigo_error  NUMBER(10),
    mensaje_error VARCHAR2(200)
);

CREATE SEQUENCE error_log_seq
START WITH 1
INCREMENT BY 1
NOCACHE
NOCYCLE;

/* =========================================================
   Solución – CASO
   ========================================================= */

DECLARE
    -- Año para el procesamiento
    v_anio_actual NUMBER := EXTRACT(YEAR FROM SYSDATE);

    -- Cursor 1: Detalle (Explícito sin parámetro)
    CURSOR c_detalle_sbif IS
        SELECT
            c.numrun,
            c.dvrun,
            tc.nro_tarjeta,
            ttc.nro_transaccion,
            ttc.fecha_transaccion,
            tt.nombre_tptran_tarjeta,
            ttc.monto_total_transaccion
        FROM cliente c
        JOIN tarjeta_cliente tc ON tc.numrun = c.numrun
        JOIN transaccion_tarjeta_cliente ttc ON ttc.nro_tarjeta = tc.nro_tarjeta
        JOIN tipo_transaccion_tarjeta tt ON tt.cod_tptran_tarjeta = ttc.cod_tptran_tarjeta
        WHERE EXTRACT(YEAR FROM ttc.fecha_transaccion) = v_anio_actual
          AND (tt.nombre_tptran_tarjeta LIKE '%Avance%'
               OR tt.nombre_tptran_tarjeta LIKE '%S%per%')
        ORDER BY ttc.fecha_transaccion ASC, c.numrun ASC;

    -- Cursor 2: Resumen (Explícito con parámetro)
    CURSOR c_resumen_sbif (p_mes_anno VARCHAR2) IS
        SELECT
            tipo_transaccion,
            SUM(monto_transaccion) total_monto,
            SUM(aporte_sbif) total_aporte
        FROM detalle_aporte_sbif
        WHERE TO_CHAR(fecha_transaccion, 'MMYYYY') = p_mes_anno
        GROUP BY tipo_transaccion;

    v_reg_sbif     c_detalle_sbif%ROWTYPE;
    v_monto_aporte NUMBER;

    -- Variables para manejo de errores
    v_cod_error   NUMBER;
    v_msg_error   VARCHAR2(200);

    /* ============================================
       Excepciones personalizadas (regla de negocio)
       ============================================ */
    e_monto_negativo        EXCEPTION;
    e_monto_cero_o_nulo     EXCEPTION;   

BEGIN
    -- Limpieza de tablas 
    EXECUTE IMMEDIATE 'TRUNCATE TABLE detalle_aporte_sbif';
    EXECUTE IMMEDIATE 'TRUNCATE TABLE resumen_aporte_sbif';

    -- Procesamiento de detalle mediante cursor 1
    OPEN c_detalle_sbif;
    LOOP
        FETCH c_detalle_sbif INTO v_reg_sbif;
        EXIT WHEN c_detalle_sbif%NOTFOUND;

        BEGIN
            /* -------------------------------
               Validación de negocio (input)
               ------------------------------- */
            IF v_reg_sbif.monto_total_transaccion < 0 THEN
                RAISE e_monto_negativo;
            END IF;

            IF v_reg_sbif.monto_total_transaccion IS NULL
               OR v_reg_sbif.monto_total_transaccion = 0 THEN
                RAISE e_monto_cero_o_nulo;   
            END IF;

            /* -------------------------------
               Cálculo del aporte SBIF
               ------------------------------- */
            BEGIN
                SELECT ROUND(v_reg_sbif.monto_total_transaccion * porc_aporte_sbif / 100)
                INTO v_monto_aporte
                FROM tramo_aporte_sbif
                WHERE v_reg_sbif.monto_total_transaccion
                      BETWEEN tramo_inf_av_sav AND tramo_sup_av_sav;

            EXCEPTION
                /* ===============================
                   Errores típicos ORACLE
                   =============================== */
                WHEN NO_DATA_FOUND THEN
                    v_monto_aporte := 0;

                WHEN TOO_MANY_ROWS THEN
                    v_monto_aporte := 0;

                WHEN ZERO_DIVIDE THEN
                    v_cod_error := SQLCODE;
                    v_msg_error := SUBSTR(SQLERRM, 1, 200);
                
                    INSERT INTO error_log
                    VALUES (
                        error_log_seq.NEXTVAL,
                        SYSDATE,
                        v_cod_error,
                        v_msg_error
                    );
                
                    v_monto_aporte := 0;
            END;

            /* -------------------------------
               Inserción en tabla detalle
               ------------------------------- */
            INSERT INTO detalle_aporte_sbif VALUES (
                v_reg_sbif.numrun,
                v_reg_sbif.dvrun,
                v_reg_sbif.nro_tarjeta,
                v_reg_sbif.nro_transaccion,
                v_reg_sbif.fecha_transaccion,
                v_reg_sbif.nombre_tptran_tarjeta,
                v_reg_sbif.monto_total_transaccion,
                v_monto_aporte
            );

        EXCEPTION
            /* ===============================
               Errores de negocio
               =============================== */
            WHEN e_monto_negativo THEN
                INSERT INTO error_log
                VALUES (
                    error_log_seq.NEXTVAL,
                    SYSDATE,
                    -20001,
                    'Monto negativo no permitido en transacción'
                );

            WHEN e_monto_cero_o_nulo THEN      
                INSERT INTO error_log
                VALUES (
                    error_log_seq.NEXTVAL,
                    SYSDATE,
                    -20002,
                    'Monto cero o nulo no permitido'
                );

            /* ===============================
               Error no controlado
               =============================== */
            WHEN OTHERS THEN
                v_cod_error := SQLCODE;
                v_msg_error := SUBSTR(SQLERRM, 1, 200);

                INSERT INTO error_log
                VALUES (
                    error_log_seq.NEXTVAL,
                    SYSDATE,
                    v_cod_error,
                    v_msg_error
                );
        END;

    END LOOP;
    CLOSE c_detalle_sbif;

    /* ---------------------------------------------------
       Procesamiento de resumen (cursor con parámetro)
       --------------------------------------------------- */
    FOR r_mes IN (
        SELECT DISTINCT TO_CHAR(fecha_transaccion, 'MMYYYY') mes
        FROM detalle_aporte_sbif
        ORDER BY mes
    ) LOOP

        BEGIN
            FOR r_res IN c_resumen_sbif(r_mes.mes) LOOP
                INSERT INTO resumen_aporte_sbif VALUES (
                    r_mes.mes,
                    r_res.tipo_transaccion,
                    r_res.total_monto,
                    r_res.total_aporte
                );
            END LOOP;

        EXCEPTION
            /* ===============================
               Error no controlado
               =============================== */
            WHEN OTHERS THEN
                v_cod_error := SQLCODE;
                v_msg_error := SUBSTR(SQLERRM, 1, 200);

                INSERT INTO error_log
                VALUES (
                    error_log_seq.NEXTVAL,
                    SYSDATE,
                    v_cod_error,
                    v_msg_error
                );
        END;

    END LOOP;

    COMMIT;

EXCEPTION
    /* ============================================
       Error no controlado a nivel proceso
       ============================================ */
    WHEN OTHERS THEN
        v_cod_error := SQLCODE;
        v_msg_error := SUBSTR(SQLERRM, 1, 200);
    
        INSERT INTO error_log
        VALUES (
            error_log_seq.NEXTVAL,
            SYSDATE,
            v_cod_error,
            v_msg_error
        );
    
        ROLLBACK;
        RAISE;
END;
/



--TABLA DETALLE_APORTE_SBIF 
SELECT
    numrun                          AS "NUMRUN",
    dvrun                           AS "DVRUN",
    nro_tarjeta                     AS "NRO_TARJETA",
    nro_transaccion                 AS "NRO_TRANSACCION",
    TO_CHAR(fecha_transaccion,'DD/MM/YYYY') AS "FECHA_TRANSACCION",
    tipo_transaccion                AS "TIPO_TRANSACCION",
    monto_transaccion               AS "MONTO_TOTAL_TRANSACCION",
    aporte_sbif                     AS "APORTE_SBIF"
FROM detalle_aporte_sbif
ORDER BY
    fecha_transaccion,
    numrun;

-- TABLA RESUMEN_APORTE_SBIF
SELECT
    mes_anno                       AS "MES_ANNO",
    tipo_transaccion               AS "TIPO_TRANSACCION",
    monto_total_transacciones      AS "MONTO_TOTAL_TRANSACCIONES",
    aporte_total_abif              AS "APORTE_TOTAL_ABIF"
FROM resumen_aporte_sbif
ORDER BY
    mes_anno,
    tipo_transaccion;

-- TABLA ERROR_LOG
SELECT * FROM error_log;