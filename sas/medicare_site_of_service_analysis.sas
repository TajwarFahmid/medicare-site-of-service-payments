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

/* 1E. Reshape to wide paired table (1 row per HCPCS code, n = 1,209) */
PROC SQL;
    CREATE TABLE proj.analytic_wide AS
    SELECT 
        f.hcpcs_code,
        f.hcpcs_desc,
        f.service_cat,
        f.is_drug,
        f.n_providers AS providers_F,
        o.n_providers AS providers_O,
        f.sum_services AS services_F,
        o.sum_services AS services_O,
        f.w_medicare_payment AS pymt_F,
        o.w_medicare_payment AS pymt_O,
        (f.w_medicare_payment - o.w_medicare_payment) AS diff_pymt_raw,
        f.log_payment AS log_pymt_F,
        o.log_payment AS log_pymt_O,
        (f.log_payment - o.log_payment) AS diff_pymt_log,
        f.markup AS markup_F,
        o.markup AS markup_O,
        f.log_markup AS log_markup_F,
        o.log_markup AS log_markup_O
    FROM proj.analytic_long (WHERE=(setting='F')) AS f
    INNER JOIN proj.analytic_long (WHERE=(setting='O')) AS o
        ON f.hcpcs_code = o.hcpcs_code
    ORDER BY f.hcpcs_code;
QUIT;

/* 1F. Paired dataset summary checks */
TITLE1 "EDA 2A: Paired Summary by Setting (N = 2,418 Rows Across 1,209 Codes)";
PROC MEANS DATA=proj.analytic_long N MEAN STD MEDIAN Q1 Q3 MIN MAX MAXDEC=2;
    CLASS setting_label;
    VAR w_submitted_charge w_allowed_amount w_medicare_payment markup log_markup log_payment;
RUN;


/*=============================================================================
  SECTION 2: QUESTION 1 - FACILITY VS. OFFICE MEDICARE PAYMENT (n = 1,209)
=============================================================================*/
TITLE1 "Q1A: Normality Diagnostics & Wilcoxon Signed-Rank Test";
PROC UNIVARIATE DATA=proj.analytic_wide NORMAL;
    VAR diff_pymt_raw diff_pymt_log;
    HISTOGRAM diff_pymt_raw diff_pymt_log / NORMAL;
    QQPLOT diff_pymt_raw diff_pymt_log / NORMAL(MU=EST SIGMA=EST);
RUN;

TITLE1 "Q1B: Paired t-Test & 95% Confidence Intervals";
PROC TTEST DATA=proj.analytic_wide H0=0;
    VAR diff_pymt_raw diff_pymt_log;
RUN;

DATA work.q1_direction;
    SET proj.analytic_wide;
    facility_lower = (diff_pymt_raw < 0);
RUN;

TITLE1 "Q1C: Share of Codes with Lower Facility Payment & Effect Sizes";
PROC FREQ DATA=work.q1_direction;
    TABLES facility_lower;
RUN;

PROC SQL;
    SELECT 
        MEAN(diff_pymt_raw) / STD(diff_pymt_raw) AS cohens_dz_raw FORMAT=6.3,
        MEAN(diff_pymt_log) / STD(diff_pymt_log) AS cohens_dz_log FORMAT=6.3,
        (EXP(MEAN(diff_pymt_log)) - 1) * 100     AS pct_diff_mean FORMAT=6.2
    FROM proj.analytic_wide;
QUIT;


/*=============================================================================
  SECTION 3: QUESTION 2 - CHARGE MARKUP BY SETTING & SERVICE CATEGORY
=============================================================================*/
TITLE1 "Q2A: Charge Markup Summary by Service Category & Setting";
PROC MEANS DATA=proj.analytic_long N MEDIAN Q1 Q3 MEAN STD MAXDEC=2;
    CLASS service_cat setting;
    VAR markup log_markup;
RUN;

TITLE1 "Q2B: Two-Way ANOVA on Log Charge Markup with Interaction";
PROC GLM DATA=proj.analytic_long PLOTS=DIAGNOSTICS;
    CLASS setting service_cat;
    MODEL log_markup = setting service_cat setting*service_cat / SS3;
    LSMEANS setting*service_cat / SLICE=service_cat;
    LSMEANS service_cat / ADJUST=TUKEY PDIFF CL ALPHA=0.05;
RUN;
QUIT;

DATA work.q2_nonp;
    SET proj.analytic_long;
    LENGTH group $20;
    group = CATX('-', service_cat, setting);
RUN;

TITLE1 "Q2C: Kruskal-Wallis Test Across All Setting-Category Groups";
PROC NPAR1WAY DATA=work.q2_nonp WILCOXON;
    CLASS group;
    VAR log_markup;
RUN;

PROC SORT DATA=work.q2_nonp;
    BY service_cat;
RUN;

TITLE1 "Q2D: Within-Category Wilcoxon Tests (Facility vs. Office)";
PROC NPAR1WAY DATA=work.q2_nonp WILCOXON;
    BY service_cat;
    CLASS setting;
    VAR log_markup;
RUN;

TITLE1 "Q2E: Sensitivity Two-Way ANOVA Excluding 'Other' Category (n = 2,188)";
PROC GLM DATA=proj.analytic_long;
    WHERE service_cat NE 'Other';
    CLASS setting service_cat;
    MODEL log_markup = setting service_cat setting*service_cat / SS3;
    LSMEANS setting*service_cat / SLICE=service_cat;
RUN;
QUIT;


/*=============================================================================
  SECTION 4: QUESTION 3 - SETTING & HIGH-MARKUP ASSOCIATION
=============================================================================*/
PROC MEANS DATA=proj.analytic_long NOPRINT;
    VAR markup;
    OUTPUT OUT=work.med_out MEDIAN=med_markup;
RUN;

DATA _NULL_;
    SET work.med_out;
    CALL SYMPUTX('med_markup', med_markup);
RUN;

DATA work.q3;
    SET proj.analytic_long;
    WHERE NOT MISSING(markup);
    LENGTH high $4 Markup_Tier $26;
    high_num = (markup > &med_markup);
    IF high_num = 1 THEN DO;
        high = 'High';
        Markup_Tier = 'High Markup (> Median)';
    END;
    ELSE DO;
        high = 'Low';
        Markup_Tier = 'Normal Markup (<= Median)';
    END;
RUN;

TITLE1 "Q3A: High-Markup Proportions by Setting";
PROC SQL;
    SELECT 
        setting,
        COUNT(*) AS n,
        SUM(high_num) AS n_high,
        COUNT(*) - SUM(high_num) AS n_low,
        MEAN(high_num) AS p_high FORMAT=PERCENT8.2
    FROM work.q3
    GROUP BY setting;
QUIT;

TITLE1 "Q3B: Chi-Squared Test, Risk Difference & Odds Ratio";
PROC FREQ DATA=work.q3;
    TABLES setting * high / CHISQ EXPECTED RELRISK RISKDIFF(EQUAL VAR=NULL) NOCOL NOPERCENT;
RUN;

PROC SQL;
    CREATE TABLE work.q3_pairs AS
    SELECT f.hcpcs_code, f.high AS high_F, o.high AS high_O
    FROM work.q3 (WHERE=(setting='F')) AS f
    INNER JOIN work.q3 (WHERE=(setting='O')) AS o
        ON f.hcpcs_code = o.hcpcs_code;
QUIT;

TITLE1 "Q3C: McNemar's Test for Paired Proportions";
PROC FREQ DATA=work.q3_pairs;
    TABLES high_F * high_O / AGREE NOROW NOCOL NOPERCENT;
RUN;


/*=============================================================================
  SECTION 5: QUESTION 4 - REGRESSION, TEXT EMBEDDINGS & FIXED EFFECTS
=============================================================================*/
/* 5A. Import 50-dim procedure text embedding and merge onto provider-level claims */
PROC IMPORT DATAFILE="&embfile" OUT=proj.emb50 DBMS=CSV REPLACE;
    GUESSINGROWS=MAX;
RUN;

/* Auto-detect the provider specialty column name in proj.cms_tx_clean */
PROC SQL NOPRINT;
    SELECT name INTO :spec_col TRIMMED
    FROM DICTIONARY.COLUMNS
    WHERE libname = 'PROJ'
      AND memname = 'CMS_TX_CLEAN'
      AND (UPCASE(name) LIKE '%SPEC%' OR UPCASE(name) LIKE '%PRVDR_TYPE%');
QUIT;
%PUT NOTE: Detected specialty column = &spec_col;

%MACRO emblist;
    %DO i = 1 %TO &ndim; emb&i %END;
%MEND;

PROC SQL;
    CREATE TABLE work.merged (DROP=emb_code) AS
    SELECT r.*, e.*
    FROM proj.cms_tx_clean AS r
    LEFT JOIN proj.emb50 (RENAME=(HCPCS_Cd=emb_code)) AS e
        ON r.hcpcs_code = e.emb_code;
QUIT;

/* 5B. Engineer model features and 60/20/20 provider-grouped (NPI) split */
DATA work.model_data;
    SET work.merged;
    WHERE medicare_payment > 0 AND total_benes > 0 AND setting IN ('F', 'O');

    log_pay  = LOG(medicare_payment);
    facility = (setting = 'F');

    LENGTH service_cat $15;
    num_code = INPUT(SUBSTR(STRIP(hcpcs_code), 1, 5), ?? 8.);
    IF NOT MISSING(num_code) THEN DO;
        IF 10021 <= num_code <= 69990 THEN service_cat = 'Surgery';
        ELSE IF 70010 <= num_code <= 79999 THEN service_cat = 'Radiology';
        ELSE IF 80047 <= num_code <= 89398 THEN service_cat = 'Pathology/Lab';
        ELSE IF 90281 <= num_code <= 99607 THEN service_cat = 'Medicine';
        ELSE service_cat = 'Other';
    END;
    ELSE service_cat = 'Other';

    rural         = (INPUT(CATS(ruca_code), ?? BEST12.) >= 4);
    individual    = (entity_type = 'I');
    log_benes     = LOG(total_benes);
    log_srv_per_b = LOG(total_services / total_benes);

    /* Group split by second-to-last NPI digit so providers never overlap splits */
    LENGTH role $5;
    npi_num = INPUT(CATS(npi), ?? 20.);
    d = MOD(FLOOR(npi_num / 10), 10);
    IF      d <= 5 THEN role = 'TRAIN';
    ELSE IF d <= 7 THEN role = 'VALID';
    ELSE                role = 'TEST';

    KEEP npi hcpcs_code log_pay facility service_cat &spec_col
         rural individual log_benes log_srv_per_b role %emblist;
RUN;

/* 5C. Macro to fit nested linear models (M1-M5) and LASSO (M6) */
%MACRO fit(id, label, effects, sel=none);
    TITLE1 "Q4: &label";
    PROC GLMSELECT DATA=work.model_data;
        PARTITION ROLEVAR=role(TRAIN='TRAIN' VALIDATE='VALID' TEST='TEST');
        CLASS service_cat &spec_col / PARAM=REFERENCE;
        MODEL log_pay = &effects / SELECTION=&sel;
        OUTPUT OUT=work.p&id(KEEP=role log_pay pred) PREDICTED=pred;
    RUN;

    PROC SQL;
        CREATE TABLE work.m&id AS
        SELECT "&label" AS model LENGTH=45,
               role,
               COUNT(*) AS n,
               1 - SUM((log_pay - pred)**2) /
                   (SUM(log_pay**2) - COUNT(*) * MEAN(log_pay)**2) AS R2,
               SQRT(MEAN((log_pay - pred)**2)) AS RMSE
        FROM work.p&id
        GROUP BY role;
    QUIT;
%MEND;

%fit(1, M1 Setting only, facility);
%fit(2, M2 + Service category, facility service_cat);
%fit(3, M3 + Specialty rural entity volume,
     facility service_cat &spec_col rural individual log_benes log_srv_per_b);
%fit(4, M4 + Setting x Category,
     facility service_cat facility*service_cat &spec_col rural individual
     log_benes log_srv_per_b);
%fit(5, M5 + Embedding,
     facility service_cat facility*service_cat &spec_col rural individual
     log_benes log_srv_per_b %emblist);
%fit(6, M6 LASSO feature selection,
     facility service_cat facility*service_cat &spec_col rural individual
     log_benes log_srv_per_b %emblist,
     sel=lasso(choose=validate stop=none));

DATA work.comparison;
    SET work.m1 work.m2 work.m3 work.m4 work.m5 work.m6;
RUN;

TITLE1 "Q4A: Model Performance on Held-Out TEST Providers";
PROC PRINT DATA=work.comparison(WHERE=(role='TEST')) NOOBS LABEL;
    VAR model n R2 RMSE;
    FORMAT R2 6.3 RMSE 6.3;
RUN;

TITLE1 "Q4B: Overfitting Check Across Train / Validation / Test Splits";
PROC PRINT DATA=work.comparison NOOBS;
    VAR model role n R2 RMSE;
    FORMAT R2 6.3 RMSE 6.3;
RUN;

/* 5D. Unadjusted facility effect across ALL records (report: beta = +0.51) */
TITLE1 "Q4B2: Unadjusted Facility Effect Across All Records";
PROC REG DATA=work.model_data;
    MODEL log_pay = facility;
RUN;
QUIT;

/* 5E. Procedure fixed-effects regression (report: beta = -0.514).
       ABSORB requires the data sorted by the absorbed variable. */
PROC SORT DATA=work.model_data OUT=work.fe_sorted;
    BY hcpcs_code;
RUN;

TITLE1 "Q4C: Procedure Fixed-Effects Regression (Absorbing HCPCS_Code)";
PROC GLM DATA=work.fe_sorted;
    ABSORB hcpcs_code;
    CLASS &spec_col;
    MODEL log_pay = facility &spec_col rural individual log_benes log_srv_per_b / SOLUTION;
RUN;
QUIT;

/* 5F. Provider-clustered SEs. Every regressor, including the specialty
       dummies, is demeaned within procedure so SURVEYREG reproduces the
       absorbed (fixed-effects) coefficients exactly. */
PROC TRANSREG DATA=work.fe_sorted DESIGN;
    MODEL CLASS(&spec_col / ZERO=FIRST);
    ID npi hcpcs_code log_pay facility rural individual log_benes log_srv_per_b;
    OUTPUT OUT=work.fe_dum(DROP=_TYPE_ _NAME_ Intercept);
RUN;

PROC STDIZE DATA=work.fe_dum OUT=work.fe_demeaned METHOD=MEAN;
    BY hcpcs_code;
    VAR log_pay facility rural individual log_benes log_srv_per_b &_trgind;
RUN;

TITLE1 "Q4D: Provider-Clustered Regression on Fully Demeaned Data";
PROC SURVEYREG DATA=work.fe_demeaned;
    CLUSTER npi;
    MODEL log_pay = facility &_trgind rural individual log_benes log_srv_per_b
          / NOINT SOLUTION CLPARM;
RUN;


/*=============================================================================
  SECTION 6: PUBLICATION-READY FIGURES FOR REPORT & SLIDES (300 DPI)
=============================================================================*/
/* Figure 1: Service Category Composition (EDA) */
TITLE1 "Figure 1: Distribution of Paired Texas HCPCS Procedures by Service Category (N = 1,209)";
PROC SGPLOT DATA=proj.analytic_wide;
    HBAR service_cat / CATEGORYORDER=RESPASC DATALABEL DATASKIN=NONE
                       FILLATTRS=(COLOR=CX2B5C8F);
    XAXIS LABEL="Number of Paired HCPCS Procedure Codes" GRID;
    YAXIS LABEL="CPT / HCPCS Service Category";
RUN;

/* Figure 2: Paired Payment Scatterplot on Log10 Scale with Parity Line (Q1) */
DATA work.plot_q1_scatter;
    SET proj.analytic_wide;
    LENGTH Direction $28;
    IF diff_pymt_raw < 0 THEN Direction = "Facility < Office (79.2%)";
    ELSE Direction = "Facility >= Office (20.8%)";
    IF _N_ = 1 THEN DO; line_x = 0.01; line_y = 0.01; END;
    ELSE IF _N_ = 2 THEN DO; line_x = 10000; line_y = 10000; END;
RUN;

TITLE1 "Figure 2: Facility vs. Office Weighted Medicare Payment (1,209 Paired Procedures)";
TITLE2 "Dashed Line Indicates Equal Payment (Parity); Points Below Indicate Lower Facility Pay";
PROC SGPLOT DATA=work.plot_q1_scatter;
    SCATTER X=pymt_O Y=pymt_F / GROUP=Direction 
            MARKERATTRS=(SYMBOL=CIRCLEFILLED SIZE=5) TRANSPARENCY=0.35;
    SERIES X=line_x Y=line_y / LINEATTRS=(PATTERN=DASH COLOR=BLACK THICKNESS=1.5)
           LEGENDLABEL="Equal Payment (Parity)";
    XAXIS TYPE=LOG LOGBASE=10 LABEL="Office Weighted Medicare Payment ($, Log Scale)" GRID;
    YAXIS TYPE=LOG LOGBASE=10 LABEL="Facility Weighted Medicare Payment ($, Log Scale)" GRID;
    KEYLEGEND / TITLE="Site-of-Service Differential" LOCATION=INSIDE POSITION=TOPLEFT;
RUN;

/* Figure 3: Histogram + Normal/KDE Curves of Log Paired Differences (Q1) */
TITLE1 "Figure 3: Distribution of Log Paired Payment Differences [log(Facility) - log(Office)]";
TITLE2 "Vertical Reference Line at 0 (No Payment Difference)";
PROC SGPLOT DATA=proj.analytic_wide;
    HISTOGRAM diff_pymt_log / BINWIDTH=0.12 FILLATTRS=(COLOR=CX4C72B0) TRANSPARENCY=0.25;
    DENSITY diff_pymt_log / TYPE=NORMAL LINEATTRS=(COLOR=CXC44E52 THICKNESS=2 PATTERN=DASH);
    DENSITY diff_pymt_log / TYPE=KERNEL LINEATTRS=(COLOR=CX1F4E78 THICKNESS=2);
    REFLINE 0 / AXIS=X LINEATTRS=(COLOR=BLACK THICKNESS=1.5 PATTERN=DOT) LABEL="Zero Diff";
    XAXIS LABEL="Log Paired Payment Difference (Facility - Office)" GRID;
    YAXIS LABEL="Percent of Procedures";
    KEYLEGEND / LOCATION=INSIDE POSITION=TOPRIGHT;
RUN;

/* Figure 4: Clustered Boxplot of Log Charge Markup by Setting & Category (Q2) */
TITLE1 "Figure 4: Charge Markup Ratio (Log Scale) by Service Category and Site of Service";
PROC SGPLOT DATA=proj.analytic_long;
    VBOX log_markup / CATEGORY=service_cat GROUP=setting_label GROUPDISPLAY=CLUSTER
                      BOXWIDTH=0.7 MEANATTRS=(SYMBOL=DIAMOND COLOR=BLACK);
    XAXIS LABEL="CPT / HCPCS Service Category";
    YAXIS LABEL="Log Charge Markup [log(Submitted Charge / Allowed Amount)]" GRID;
    KEYLEGEND / TITLE="Site of Service" LOCATION=OUTSIDE POSITION=BOTTOM;
RUN;

/* Figure 5: Interaction Profile Plot of Mean Log Markup with 95% CIs (Q2) */
PROC MEANS DATA=proj.analytic_long NOPRINT NWAY;
    CLASS service_cat setting_label;
    VAR log_markup;
    OUTPUT OUT=work.q2_profile MEAN=mean_log_markup LCLM=lcl UCLM=ucl;
RUN;

TITLE1 "Figure 5: Interaction Profile of Mean Log Charge Markup with 95% Confidence Intervals";
PROC SGPLOT DATA=work.q2_profile;
    SERIES X=service_cat Y=mean_log_markup / GROUP=setting_label 
           MARKERS MARKERATTRS=(SYMBOL=CIRCLEFILLED SIZE=8) LINEATTRS=(THICKNESS=2.5);
    SCATTER X=service_cat Y=mean_log_markup / GROUP=setting_label 
            YERRORLOWER=lcl YERRORUPPER=ucl MARKERATTRS=(SIZE=0);
    XAXIS LABEL="CPT / HCPCS Service Category";
    YAXIS LABEL="Mean Log Charge Markup (95% CI)" GRID;
    KEYLEGEND / TITLE="Site of Service" LOCATION=INSIDE POSITION=TOPLEFT;
RUN;

/* Figure 6: Proportion of Procedures with High Markup by Setting (Q3) */
TITLE1 "Figure 6: Proportion of Procedures with High Markup by Setting";
PROC SGPLOT DATA=work.q3;
    VBAR setting / RESPONSE=high_num STAT=MEAN DATALABEL;
    XAXIS LABEL="Place of Service (F= Facility, O= Office)";
    YAXIS LABEL="Proportion with high markup";
RUN;

TITLE;
ODS GRAPHICS OFF;
