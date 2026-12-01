"""Build 50-dimensional Latent Semantic Analysis (TF-IDF + Truncated SVD)
text embeddings for 2024 CMS Texas HCPCS procedure descriptions.

Produces ``hcpcs_embedding_50.csv`` with columns ``HCPCS_Cd, emb1..emb50``,
ready to merge into the SAS statistical modeling pipeline
(``sas/medicare_site_of_service_analysis.sas``).

Usage
-----
    python python/make_embedding.py \
        --input data/medicare_tx_full.csv \
        --output data/hcpcs_embedding_50.csv \
        --n-components 50 \
        --random-state 5301
"""

from __future__ import annotations

import argparse
from pathlib import Path

import pandas as pd
from sklearn.decomposition import TruncatedSVD
from sklearn.feature_extraction.text import TfidfVectorizer


def build_embeddings(
    input_csv: Path,
    output_csv: Path,
    state: str | None = "TX",
    n_components: int = 50,
    min_df: int = 2,
    random_state: int = 5301,
) -> pd.DataFrame:
    """Extract unique HCPCS descriptions and compress TF-IDF n-grams via Truncated SVD."""
    df = pd.read_csv(input_csv, dtype=str, low_memory=False)
    if state and "Rndrng_Prvdr_State_Abrvtn" in df.columns:
        df = df[df["Rndrng_Prvdr_State_Abrvtn"] == state]

    codes = (
        df[["HCPCS_Cd", "HCPCS_Desc"]]
        .dropna(subset=["HCPCS_Cd"])
        .drop_duplicates(subset=["HCPCS_Cd"])
        .sort_values("HCPCS_Cd")
        .reset_index(drop=True)
    )
    codes["HCPCS_Desc"] = codes["HCPCS_Desc"].fillna("")

    vectorizer = TfidfVectorizer(
        stop_words="english",
        ngram_range=(1, 2),
        min_df=min_df,
    )
    tfidf = vectorizer.fit_transform(codes["HCPCS_Desc"])

    svd = TruncatedSVD(n_components=n_components, random_state=random_state)
    reduced = svd.fit_transform(tfidf)

    emb_cols = [f"emb{i}" for i in range(1, n_components + 1)]
    out_df = pd.concat(
        [codes[["HCPCS_Cd"]], pd.DataFrame(reduced, columns=emb_cols)],
        axis=1,
    )

    output_csv.parent.mkdir(parents=True, exist_ok=True)
    out_df.to_csv(output_csv, index=False)

    print(
        f"Saved {len(out_df):,} HCPCS codes x {n_components} SVD dimensions "
        f"(from {tfidf.shape[1]:,} TF-IDF features; "
        f"explained variance = {svd.explained_variance_ratio_.sum():.1%}) -> {output_csv}"
    )
    return out_df


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Build TF-IDF + Truncated SVD embeddings for CMS HCPCS descriptions."
    )
    parser.add_argument(
        "--input",
        type=Path,
        required=True,
        help="Path to the 2024 CMS Medicare Physician & Other Practitioners CSV.",
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=Path("data/hcpcs_embedding_50.csv"),
        help="Output CSV path for the 50-dimensional HCPCS embeddings.",
    )
    parser.add_argument(
        "--state",
        type=str,
        default="TX",
        help="Optional state abbreviation filter (default: TX).",
    )
    parser.add_argument(
        "--n-components",
        type=int,
        default=50,
        help="Number of Truncated SVD dimensions (default: 50).",
    )
    parser.add_argument(
        "--random-state",
        type=int,
        default=5301,
        help="Random seed for Truncated SVD reproducibility (default: 5301).",
    )
    args = parser.parse_args()

    build_embeddings(
        input_csv=args.input,
        output_csv=args.output,
        state=args.state,
        n_components=args.n_components,
        random_state=args.random_state,
    )


if __name__ == "__main__":
    main()
