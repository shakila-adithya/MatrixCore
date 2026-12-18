# Training (PC side)

`pc_trainer/iris.csv` is the classic iris data set: 150 flowers, 50 each of setosa, versicolor and virginica, with four measurements in cm (Fisher, 1936; UCI Machine Learning Repository). It was exported once from scikit-learn's bundled copy so training needs no extra packages.

`pc_trainer/train.py` uses only the Python standard library:

1. Splits the flowers into 5 stratified folds. Fold 0 (30 flowers) is the test set; training uses the other 120.
2. Trains a 4-4-3 network with ReLU, softmax cross-entropy and momentum SGD (best of 4 random starts).
3. Converts it to int8 weights, int32 biases and one shift, using the same integer arithmetic as the hardware.
4. Reports float and int8 accuracy, a confusion matrix and 5-fold cross-validation, and writes `../../software/inference/nn_model.json`.

```bash
python training/pc_trainer/train.py
python scripts/generate/generate_nn_artifacts.py
```
