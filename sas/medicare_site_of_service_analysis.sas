/*=============================================================================
  ASDS 5301 FINAL PROJECT - COMPLETE STATISTICAL & VISUALIZATION PIPELINE
  Title:    Same Procedure, Different Price: Medicare Site-of-Service
            Payments in Texas
  Course:   ASDS 5301 
  Team:     Tajwar Fahmid, Shreya Silwal, Sejal Dulal

  HOW TO RUN
    1. Upload to your SAS Studio home folder:
         - the CMS Texas CSV (Medicare Physician & Other Practitioners by
           Provider and Service, 2024, filtered to Texas, 28 columns)
         - hcpcs_embedding_50.csv  (created by make_embedding.py, Python /
           scikit-learn: TF-IDF + Truncated SVD of HCPCS descriptions,
           50 dimensions, random seed 5301)
    2. Change the three paths below to YOUR SAS user folder.
    3. First run only: uncomment SECTION 0 to build proj.cms_tx_clean.
    4. Run the whole program. Every table and figure in the report is
       produced here (sections are labelled to match the report).
=============================================================================*/

%LET home  = /home/u64591785;                      /* <-- change me */
%LET rawfile = &home/medicare_tx_full.csv;            /* <-- change me */
%LET embfile = &home/hcpcs_embedding_50.csv;          /* <-- change me */
%LET ndim    = 50;   /* number of embedding dimensions */

LIBNAME proj "&home";

OPTIONS NODATE NONUMBER;
ODS GRAPHICS ON / RESET=ALL IMAGEFMT=PNG WIDTH=7.5IN HEIGHT=4.8IN ANTIALIASMAX=5000;


/*=============================================================================
  SECTION 0 (FIRST RUN ONLY): IMPORT CMS CSV AND STANDARDIZE COLUMN NAMES
  Uncomment this block the first time. It saves proj.cms_tx_clean so later
  runs skip the ~10 minute import.
=============================================================================*/
/*
PROC IMPORT DATAFILE="&rawfile" OUT=work.raw DBMS=CSV REPLACE;
    GUESSINGROWS=MAX;
RUN;

DATA proj.cms_tx_clean;
    SET work.raw(RENAME=(
        Rndrng_NPI          = npi
        HCPCS_Cd            = hcpcs_code
        HCPCS_Desc          = hcpcs_desc
        HCPCS_Drug_Ind      = is_drug
        Place_Of_Srvc       = setting
        Tot_Benes           = total_benes
        Tot_Srvcs           = total_services
        Avg_Sbmtd_Chrg      = submitted_charge
        Avg_Mdcr_Alowd_Amt  = allowed_amount
        Avg_Mdcr_Pymt_Amt   = medicare_payment
        Avg_Mdcr_Stdzd_Amt  = std_payment
        Rndrng_Prvdr_RUCA   = ruca_code
        Rndrng_Prvdr_Ent_Cd = entity_type
        Rndrng_Prvdr_Type   = specialty));
RUN;
*/



/*=============================================================================
  SECTION 1: RAW EDA & PAIRED DATASET PREPROCESSING
=============================================================================*/
/* 1A. Summary statistics and frequencies on raw Texas claims (N = 686,647) */
TITLE1 "EDA 1A: Raw Texas Provider-Service Summary Statistics";
PROC MEANS DATA=proj.cms_tx_clean N NMISS MEAN STD MEDIAN Q1 Q3 MIN MAX MAXDEC=2;
    VAR total_benes total_services submitted_charge allowed_amount medicare_payment std_payment;
RUN;

TITLE1 "EDA 1B: Raw Texas Frequencies by Setting, Drug Status & Entity Type";
PROC FREQ DATA=proj.cms_tx_clean;
    TABLES setting is_drug entity_type / MISSING;
RUN;

/* 1B. Filter to valid positive records in Facility (F) or Office (O) */
DATA work.cms_tx_valid;
    SET proj.cms_tx_clean;
    WHERE setting IN ('F', 'O')
      AND NOT MISSING(hcpcs_code)
      AND total_services > 0
      AND submitted_charge > 0
      AND allowed_amount > 0
      AND medicare_payment > 0;
RUN;

/* 1C. Compute service-weighted averages per (HCPCS code, setting) and keep paired codes */
PROC SQL;
    CREATE TABLE work.code_setting_agg AS
    SELECT 
        hcpcs_code,
        MAX(hcpcs_desc) AS hcpcs_desc,
        MAX(is_drug) AS is_drug,
        setting,
        COUNT(*) AS n_providers,
        SUM(total_benes) AS sum_benes,
        SUM(total_services) AS sum_services,
        SUM(submitted_charge * total_services) / SUM(total_services) AS w_submitted_charge,
        SUM(allowed_amount * total_services)   / SUM(total_services) AS w_allowed_amount,
        SUM(medicare_payment * total_services) / SUM(total_services) AS w_medicare_payment
    FROM work.cms_tx_valid
    GROUP BY hcpcs_code, setting;

    CREATE TABLE work.paired_codes AS
    SELECT hcpcs_code
    FROM work.code_setting_agg
    GROUP BY hcpcs_code
    HAVING COUNT(DISTINCT setting) = 2;

    CREATE TABLE work.analytic_long AS
    SELECT a.*
    FROM work.code_setting_agg AS a
    INNER JOIN work.paired_codes AS p
        ON a.hcpcs_code = p.hcpcs_code
    ORDER BY a.hcpcs_code, a.setting;
QUIT;

/* 1D. Add service categories, charge markup, and log-transformed outcomes (N = 2,418) */
DATA proj.analytic_long;
    SET work.analytic_long;
    LENGTH service_cat $15 setting_label $10;
    
    setting_label = IFC(setting = 'F', 'Facility', 'Office');
    
    num_code = INPUT(SUBSTR(STRIP(hcpcs_code), 1, 5), ?? 8.);
    IF NOT MISSING(num_code) THEN DO;
        IF 10021 <= num_code <= 69990 THEN service_cat = 'Surgery';
        ELSE IF 70010 <= num_code <= 79999 THEN service_cat = 'Radiology';
        ELSE IF 80047 <= num_code <= 89398 THEN service_cat = 'Pathology/Lab';
        ELSE IF 90281 <= num_code <= 99607 THEN service_cat = 'Medicine';
        ELSE service_cat = 'Other';
    END;
    ELSE service_cat = 'Other';

    markup      = w_submitted_charge / w_allowed_amount;
    log_markup  = LOG(markup);
    log_payment = LOG(w_medicare_payment);
    
    DROP num_code;
RUN;
