from setuptools import setup


setup(
    name="commandworkspace-proof",
    version="0.1.0",
    py_modules=["commandworkspace_proof"],
    entry_points={
        "console_scripts": [
            "commandworkspace-proof=commandworkspace_proof:main",
        ],
    },
)
